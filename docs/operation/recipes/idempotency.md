---
description: Dex::Operation recipe — build a run-once idempotency layer with a scoped key, result replay, and optional expiry.
---

# Idempotency

## What it does

Ensures an operation runs at most once for a given scoped key. The first call executes normally and records the outcome. Repeat calls with the same key skip `perform` and return the cached result (or re-raise the cached error).

Built on two `Dex::Layer` primitives: `capture_outcome` (to record what happened) and `replay_outcome` (to replay it on subsequent calls).

## When to reach for it

- Webhook handlers that can be delivered more than once – payment provider callbacks, partner notifications.
- HTTP endpoints with retry-safe semantics – clients resending the same `Idempotency-Key` header.
- Cron jobs whose trigger is not guaranteed unique – belt-and-suspenders safety against double-fires.
- Background jobs retried by the job framework – the second retry reads the cached success instead of double-charging.

## The schema

One table, one row per idempotent execution:

```ruby
create_table :operation_idempotency do |t|
  t.string :idempotency_key, null: false
  t.string :execution_id, null: false
  t.string :operation_name, null: false
  t.string :status, null: false          # completed / error
  t.jsonb :result
  t.string :error_code
  t.string :error_message
  t.jsonb :error_details
  t.timestamps
end

add_index :operation_idempotency, :idempotency_key, unique: true
```

```ruby
class OperationIdempotencyRecord < ApplicationRecord
  self.table_name = "operation_idempotency"

  def terminal? = %w[completed error].include?(status)
  def completed? = status == "completed"
  def error? = status == "error"
end
```

## The layer

```ruby
# app/lib/layers/idempotency.rb
module Layers
  class Idempotency < Dex::Layer
    module DSL
      def once(*props, expires_in: nil, &key_block)
        set(:once, props: props, expires_in: expires_in, key: key_block)
      end
    end

    def call(ctx, &next_step)
      settings = ctx.operation.class.settings_for(:once)
      return next_step.call unless settings[:props] || settings[:key]

      key = derive_key(ctx, settings)
      record = OperationIdempotencyRecord.find_by(idempotency_key: key)

      if record && !expired?(record, settings[:expires_in])
        return replay_outcome(record, ctx.operation.class)
      end

      capture_outcome(next_step) do |outcome|
        persist(ctx, key, outcome)
      end
    end

    private

    def derive_key(ctx, settings)
      op = ctx.operation
      return op.instance_exec(&settings[:key]) if settings[:key]

      Dex::Id.scope_key(
        op.class.name,
        **settings[:props].to_h { |p| [p, op.public_send(p)] }
      )
    end

    def expired?(record, expires_in)
      return false unless expires_in

      record.created_at < expires_in.ago
    end

    def persist(ctx, key, outcome)
      attrs = {
        idempotency_key: key,
        execution_id: ctx.id,
        operation_name: ctx.operation.class.name,
        status: outcome[:status].to_s
      }

      case outcome[:status]
      when :completed
        attrs[:result] = Dex::Operation::ResultCoder.encode(
          outcome[:result], ctx.operation.class
        )
      when :error
        attrs[:error_code] = outcome[:code].to_s
        attrs[:error_message] = outcome[:message]
        attrs[:error_details] = outcome[:details]
      end

      OperationIdempotencyRecord.create!(attrs)
    end
  end
end
```

`replay_outcome` handles both terminal states: it returns the decoded result for `completed` records (type-coerced via the operation's `success` type), and raises the reconstructed `Dex::Error` for `error` records. Non-terminal states raise `ArgumentError` – the layer only stores terminal outcomes here, so that never triggers.

## DSL usage

```ruby
class Operation < Dex::Operation
  use Layers::Idempotency, before: :transaction
end
```

```ruby
class Payment::Capture < Operation
  prop :order_id, Integer
  prop :amount_cents, Integer

  success _Ref(Payment)
  error :card_declined

  once :order_id, :amount_cents, expires_in: 24.hours

  def perform
    Stripe::Charge.create!(
      order_id: order_id, amount: amount_cents
    )
  end
end
```

Calling twice with the same args returns the cached result from the first call:

```ruby
first  = Payment::Capture.new(order_id: 7, amount_cents: 1999).call  # runs
second = Payment::Capture.new(order_id: 7, amount_cents: 1999).call  # replays

first.value == second.value  # => true (same payment round-tripped)
```

### Custom key block

`once` also accepts a block for full control over the key:

```ruby
class Webhook::Process < Operation
  prop :provider_event_id, String

  once { "webhook:#{provider_event_id}" }

  def perform
    # ...
  end
end
```

## Pipeline position

Place the layer **before** `transaction`. The idempotency check reads the records table outside any per-operation transaction, and the `capture_outcome` block persists the cached result after the transaction commits – so a rolled-back operation isn't mistakenly cached as "completed".

```ruby
use Layers::Idempotency, before: :transaction
```

## Testing

```ruby
require "test_helper"

class IdempotencyTest < Minitest::Test
  def setup
    setup_test_database
    OperationIdempotencyRecord.delete_all
  end

  def test_second_call_replays_cached_result
    counter = 0
    op = Class.new(Dex::Operation) do
      use Layers::Idempotency, before: :transaction
      prop :order_id, Integer
      once :order_id
      define_method(:perform) do
        counter += 1
        { order_id: order_id, run: counter }
      end
    end

    first = op.call!(order_id: 7)
    second = op.call!(order_id: 7)

    assert_equal 1, counter
    assert_equal first, second
  end

  def test_cached_error_re_raises
    op = Class.new(Dex::Operation) do
      use Layers::Idempotency, before: :transaction
      prop :order_id, Integer
      error :rejected
      once :order_id
      def perform = error!(:rejected, "bad")
    end

    first = op.call(order_id: 7)
    second = op.call(order_id: 7)

    assert first.error?
    assert second.error?
    assert_equal :rejected, second.code
  end
end
```

## Variations / notes

- **Key strategies** – `once :prop1, :prop2` builds a namespaced key via `Dex::Id.scope_key`. A block gives you full control – it runs in the operation's context, so it reads props and metadata directly: `once { meta[:idempotency_key] }` picks up `op.meta(idempotency_key: "wh-123")`.
- **Expiry** – `expires_in: 24.hours` bypasses the cached record once it's older than the threshold, letting the operation run fresh. Omit for permanent cache.
- **Ticket vs idempotency** – don't confuse this with [async ticket tracking](/operation/async). Tickets persist every async execution for status polling. Idempotency persists keyed executions to deduplicate repeats. They solve different problems; they can coexist.
- **Concurrency** – the schema has a unique index on `idempotency_key`. Two concurrent first-calls race on `create!`; the loser hits a uniqueness violation, which you may want to rescue and re-read. Extend `persist` if your workload needs that guarantee.
- **Exceptions** – this layer caches business errors (`error!`) but not infrastructure exceptions (`RuntimeError`, timeouts). `capture_outcome` yields `status: :failed` for crashes; add a branch in `persist` if you want to cache them too.
