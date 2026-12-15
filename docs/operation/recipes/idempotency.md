---
description: "Dex::Operation example stores a result under a unique key and replays it on later calls. Handle concurrent attempts, stale claims and expiry."
---

# Idempotency

If a client retries a payment after a timeout, it may need the first result even if the order is now paid. This layer saves the result under an application key. A repeat call with the same key can return that result before checking the current order status.

Use the same key for retries of one request. A process exit or a failed write can leave a claim pending. Review the [limits](#limits) before using this for external payments.

## How it works

1. **Claim.** Before guards run, the layer inserts a `pending` row for the key. The unique index allows only one execution to create the row.
2. **Run.** The claiming execution runs the rest of the pipeline – guards, transaction, `perform`.
3. **Finish.** A success or business error turns the row into `completed` or `error` with the outcome. A crash (any other exception) deletes the row and re-raises.
4. **Repeat.** A later call finds the row. `completed` and `error` rows are replayed. A `pending` row means another execution holds the key, and the layer raises `Layers::Idempotency::InProgress`.
5. **Expire.** With `expires_in:`, a finished row older than the window is deleted before claiming, so the next call runs fresh. A `pending` row never expires this way.

## The schema

The unique index allows one row per key.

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

`replay_outcome` decodes a completed result or raises a reconstructed `Dex::Error`. Handle `pending` separately.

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

A second call with the same key returns the stored payment before the `:already_paid` guard runs.

<!-- example: Application-specific payment and order -->
```ruby
first  = Payment::Capture.call(order: order, amount_cents: 1999)  # runs
second = Payment::Capture.call(order: order, amount_cents: 1999)  # replays

first.value == second.value  # => true (same payment, reloaded by ID)
```

### Custom key block

Use a block to derive a custom key from the operation's inputs or metadata.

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

Register the layer with `after: :trace`. Dex checks permission on every call, including replays, and assigns each call a trace frame.

A replay can then return the stored payment before the `:already_paid` guard runs. For a new call the layer sees the outcome after the transaction ends and the result layer checks the return type. It records guard failures and mapped exceptions as business errors.

## Testing

Give test operations names because the class name is part of the key.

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
- **Enclosing transactions.** If the caller has a transaction open, other connections cannot see the claim until it commits. A competing PostgreSQL insert can wait on the unique index. Rolling back the outer transaction removes both the claim and the stored outcome.
- **Expiry.** Dex measures `expires_in:` from `updated_at` when the next call tries to claim that key. Prune unused rows separately.

## Choosing a key and retry policy

- **Key strategies** – `once :prop1, :prop2` builds a namespaced key via `Dex::Id.scope_key` from the props' serialized values. A block gives you full control – `once { meta[:idempotency_key] }` picks up `op.meta(idempotency_key: "wh-123")`.
- **Async tickets** track the status of one queued call. Two jobs can have separate [tickets](/operation/async) and share an idempotency key.
- **In-flight duplicates** – configure the job framework to retry `InProgress` with backoff. In a controller, rescue it and answer `409 Conflict`.
