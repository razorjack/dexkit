---
description: Dex::Operation recipe – claim a scoped key before running and replay the original success or business error until expiry.
---

# Idempotency

## What it does

The first call claims a key and stores its success or business error, including a guard rejection. A repeat call replays that outcome before guards run. If another call still holds the key, the layer raises `InProgress`. An unhandled exception releases the claim so a retry can run again.

The layer uses `capture_outcome` to record what happened and `replay_outcome` to reconstruct the result. A process exit or a failed write can leave a claim pending. See [Limits](#limits) before using this for external side effects.

## When to reach for it

- Webhook handlers that can be delivered more than once – payment provider callbacks, partner notifications.
- HTTP endpoints with retry-safe semantics – clients resending the same `Idempotency-Key` header.
- Scheduled work where two workers might pick up the same task.
- Background jobs retried by the job framework – a retry after a stored success or business error replays it instead of running again.

## How it works

1. **Claim.** Before guards run, the layer inserts a `pending` row for the key. The unique index allows only one execution to create the row.
2. **Run.** The claiming execution runs the rest of the pipeline – guards, transaction, `perform`.
3. **Finish.** A success or business error turns the row into `completed` or `error` with the outcome. A crash (any other exception) deletes the row and re-raises.
4. **Repeat.** A later call finds the row. `completed` and `error` rows are replayed. A `pending` row means another execution holds the key, and the layer raises `Layers::Idempotency::InProgress`.
5. **Expire.** With `expires_in:`, a finished row older than the window is deleted before claiming, so the next call runs fresh. A `pending` row never expires this way.

## The schema

One table, one row per idempotency key:

<!-- recipe: schema -->
```ruby
create_table :operation_idempotency do |t|
  t.string :idempotency_key, null: false
  t.string :execution_id, null: false
  t.string :operation_name, null: false
  t.string :status, null: false          # pending / completed / error
  t.jsonb :result
  t.string :error_code
  t.string :error_message
  t.jsonb :error_details
  t.timestamps
end

add_index :operation_idempotency, :idempotency_key, unique: true
```

<!-- recipe: model -->
```ruby
class OperationIdempotencyRecord < ApplicationRecord
  self.table_name = "operation_idempotency"
end
```

## The layer

<!-- recipe: layer -->
```ruby
# app/lib/layers/idempotency.rb
module Layers
  class Idempotency < Dex::Layer
    # Another execution holds the key and has not finished. Raised instead
    # of returned as an Err, so a job retries and an endpoint can answer 409.
    class InProgress < StandardError; end

    FINISHED = %w[completed error].freeze

    module DSL
      def once(*props, expires_in: nil, &key)
        if props.empty? == key.nil?
          raise ArgumentError, "once takes prop names or a key block: `once :order_id` or `once { meta[:key] }`"
        end

        unknown = props.reject { |name| name.is_a?(Symbol) && literal_properties.any? { |p| p.name == name } }
        unless unknown.empty?
          raise ArgumentError, "once references undeclared prop(s) #{unknown.map(&:inspect).join(", ")}"
        end

        valid_expiry = expires_in.nil? ||
          ((expires_in.is_a?(Numeric) || expires_in.is_a?(ActiveSupport::Duration)) && expires_in.to_f.positive?)
        raise ArgumentError, "once expires_in: must be a positive duration, e.g. 24.hours" unless valid_expiry

        set(:once, props: props, key: key, expires_in: expires_in)
      end
    end

    def call(ctx, &next_step)
      settings = ctx.operation.class.settings_for(:once)
      return next_step.call if settings.empty?

      record = claim(ctx, idempotency_key(ctx, settings), settings[:expires_in])
      unless record.previously_new_record?
        raise InProgress, "#{record.operation_name} is already running for this key" if record.status == "pending"

        return replay_outcome(record, ctx.operation.class)
      end

      capture_outcome(next_step) { |outcome| finish(record, outcome, ctx.operation.class) }
    end

    private

    # Keys are namespaced by the operation class. Prop values come from
    # props_to_h, the stable serialized form (a _Ref prop contributes its ID).
    def idempotency_key(ctx, settings)
      op = ctx.operation
      name = op.class.name or raise ArgumentError, "Layers::Idempotency requires a named operation class"

      if settings[:key]
        value = op.instance_exec(&settings[:key])
        unless value.is_a?(String) && !value.strip.empty?
          raise ArgumentError, "#{name} once block must return a non-blank String, got #{value.inspect}"
        end

        "#{name}/#{value}"
      else
        values = op.props_to_h.slice(*settings[:props].map(&:to_s))
        Dex::Id.scope_key(name, **values.transform_keys(&:to_sym))
      end
    end

    # Deleting only finished rows means an expired key is refreshed without
    # a unique-index violation and without taking over a live claim.
    def claim(ctx, key, expires_in)
      if expires_in
        OperationIdempotencyRecord
          .where(idempotency_key: key, status: FINISHED, updated_at: ...(Time.current - expires_in))
          .delete_all
      end

      OperationIdempotencyRecord.create_or_find_by!(idempotency_key: key) do |record|
        record.execution_id = ctx.id
        record.operation_name = ctx.operation.class.name
        record.status = "pending"
      end
    end

    def finish(record, outcome, operation_class)
      case outcome[:status]
      when :completed
        result = Dex::Operation::ResultCoder.encode(outcome[:result], operation_class)
        record.update!(status: "completed", result: result)
      when :error
        record.update!(
          status: "error",
          error_code: outcome[:code].to_s,
          error_message: outcome[:message],
          error_details: Dex::Wire::Sanitizer.call(outcome[:details])
        )
      when :failed
        record.destroy!
      end
    end
  end
end
```

`replay_outcome` handles both finished states: it returns the decoded result for `completed` rows (type-coerced via the operation's `success` type) and raises the reconstructed `Dex::Error` for `error` rows, which `.call` turns into the same `Err` the first caller got.

## DSL usage

<!-- recipe: base -->
```ruby
class Operation < Dex::Operation
  use Layers::Idempotency, after: :trace
end
```

<!-- example: Application-specific operation -->
```ruby
class Payment::Capture < Operation
  prop :order, _Ref(Order)
  prop :amount_cents, Integer

  success _Ref(Payment)
  error :card_declined

  guard(:already_paid, "Order is already paid") { order.paid? }

  once :order, :amount_cents, expires_in: 24.hours

  def perform
    Payment.create!(order: order, amount_cents: amount_cents, charge_id: charge!)
  end
end
```

Calling twice with the same args returns the payment from the first call. The second call does not fail the `already_paid` guard, because the layer replays before the guards run:

<!-- example: Application-specific payment and order -->
```ruby
first  = Payment::Capture.call(order: order, amount_cents: 1999)  # runs
second = Payment::Capture.call(order: order, amount_cents: 1999)  # replays

first.value == second.value  # => true (same payment, reloaded by ID)
```

### Custom key block

`once` also accepts a block for full control over the key. It runs in the operation's context and must return a non-blank String; the layer prefixes it with the class name:

<!-- example: Alternative key declaration -->
```ruby
class Webhook::Process < Operation
  prop :provider_event_id, String

  once { "event:#{provider_event_id}" }

  def perform
    # ...
  end
end
```

## Pipeline position

Place the layer with `after: :trace`, directly outside `:result`:

- **Before `:guard`** – a repeat call replays the original outcome even after the state the guards check has changed. Placed below the guards, the second `Payment::Capture` call above would fail `already_paid` instead of returning the payment.
- **Outside `:result`** – the layer stores a success only after the `success` type check passed, and it sees guard failures, `error!`, and `rescue_from` conversions as business errors to replay.
- **Outside `:transaction`** – the claim is committed before `perform` runs, and the outcome is stored after the operation's transaction commits or rolls back.
- **Inside `:trace`** – a replayed call still gets a trace frame.

Authorization is not a pipeline layer; it runs before the pipeline on every call, replays included.

## Testing

Keys include the class name, so test operations need names – nest them in the test class:

<!-- recipe: test -->
```ruby
require "test_helper"

class IdempotencyTest < ActiveSupport::TestCase
  class Charge < Operation
    prop :order_id, Integer
    success Hash
    error :rejected
    once :order_id

    def perform
      error!(:rejected, "bad") if order_id.negative?
      { order_id: order_id, charged_at: Time.current.iso8601(6) }
    end
  end

  test "a repeat call replays the stored result" do
    first = Charge.call!(order_id: 7)
    second = Charge.call!(order_id: 7)

    assert_equal first, second
  end

  test "a repeat call replays the stored business error" do
    first = Charge.call(order_id: -1)
    second = Charge.call(order_id: -1)

    assert_equal :rejected, first.code
    assert_equal :rejected, second.code
    assert_equal "bad", second.message
  end

  test "a held key raises InProgress" do
    OperationIdempotencyRecord.create!(
      idempotency_key: "#{Charge.name}/order_id=8",
      execution_id: "op_other", operation_name: Charge.name, status: "pending"
    )

    assert_raises(Layers::Idempotency::InProgress) { Charge.call(order_id: 8) }
  end
end
```

## Limits

- **JSON round trip.** A replayed value has gone through JSON. With a `success` type, the value is rebuilt from that type (a `_Ref` is reloaded by ID, a `Date` is parsed). Without one, or inside a `Hash`, values come back as JSON data: Hash keys become Symbols, but Symbols, Times, and other objects nested inside come back as Strings. Business error details are stored through `Dex::Wire::Sanitizer`, so a guard failure's `guard: :already_paid` replays as `guard: "already_paid"` and an exception in details replays as `"Class: message"`. Declare a `success` type and keep results and details JSON-shaped.
- **Every business error is replayed.** That includes transient codes such as `:lock_timeout` from a layer inside this one. Put such layers outside the idempotency layer, or delete the row in `finish` for codes you want to retry.
- **Stale claims need reconciliation.** If the process exits after claiming or `finish` fails to persist the outcome, a row can stay `pending`. Observer failures are logged through `Dex.warn`. Check that the worker has stopped and whether its work committed before releasing a claim. Deleting a row on age alone can let a second worker repeat the work.
- **Retries can repeat committed work.** For example, an exception in `after_commit` can release the claim after the database write succeeded. Pass a stable idempotency key to external providers and enforce uniqueness for local writes where needed. A fresh call gets a new `ctx.id`, so that ID cannot deduplicate separate calls.
- **Ambient transactions.** When the operation runs inside a transaction it doesn't own, the claim row is part of that transaction: other connections can't see it until commit (PostgreSQL makes a concurrent claim wait on the unique index), and a rollback removes the claim and the stored outcome together. Call idempotent operations outside transactions where possible.
- **Expiry is per key, at claim time.** `expires_in:` is measured from when the outcome was stored (`updated_at`). Expired rows are deleted lazily, by the next call with that key; prune old rows separately if the table grows.

## Variations / notes

- **Key strategies** – `once :prop1, :prop2` builds a namespaced key via `Dex::Id.scope_key` from the props' serialized values. A block gives you full control – `once { meta[:idempotency_key] }` picks up `op.meta(idempotency_key: "wh-123")`.
- **Ticket vs idempotency** – don't confuse this with [async ticket tracking](/operation/async). Tickets persist every async execution for status polling. Idempotency persists keyed executions to deduplicate repeats. They solve different problems; they can coexist.
- **In-flight duplicates** – configure the job framework to retry `InProgress` with backoff. In a controller, rescue it and answer `409 Conflict`.
