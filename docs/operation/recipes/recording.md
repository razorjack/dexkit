---
description: "Dex::Operation recording example stores the outcome of each call that reaches the layer, including guard failures and exceptions."
---

# Outcome Recording

Use this layer to investigate a series of attempts, for example when a customer retries a payment. Each call that reaches the layer can produce its own row, including a rejected guard or an exception.

A denial before the pipeline starts leaves no row. A failed recording write produces a warning, and an enclosing transaction can still roll back the row. Account for these gaps before relying on the records for an audit.

## Ticket vs record

[Async tickets](/operation/async) track the current status of an enqueued operation for polling and `wait`/`wait!`. Recording works for both synchronous and asynchronous calls. A job that runs twice can have one ticket and two records with the same `execution_id`.

## The schema

<!-- recipe: schema -->
```ruby
create_table :operation_records do |t|
  t.string :execution_id, null: false
  t.string :name, null: false
  t.string :trace_id
  t.string :actor_type
  t.string :actor_id
  t.string :status, null: false          # completed / error / failed
  t.jsonb :params
  t.jsonb :result
  t.string :error_code
  t.string :error_message
  t.jsonb :error_details
  t.datetime :performed_at, null: false
  t.timestamps
end

# Not unique: a retried ticketed job runs again under the same execution_id.
add_index :operation_records, :execution_id
add_index :operation_records, :name
add_index :operation_records, :trace_id
add_index :operation_records, [:actor_type, :actor_id]
```

<!-- recipe: model -->
```ruby
class OperationRecord < ApplicationRecord
end
```

## The layer

<!-- recipe: layer -->
```ruby
# app/lib/layers/recording.rb
module Layers
  class Recording < Dex::Layer
    module DSL
      def record(enabled = true, params: true, result: true)
        unless [enabled, params, result].all? { |flag| flag == true || flag == false }
          raise ArgumentError, "record takes true/false for enabled, params:, and result:"
        end

        set(:recording, enabled: enabled, params: params, result: result)
      end
    end

    def call(ctx, &next_step)
      settings = ctx.operation.class.settings_for(:recording)
      return next_step.call unless settings.fetch(:enabled, false)

      capture_outcome(next_step) do |outcome|
        persist(ctx, settings, outcome)
      end
    end

    private

    def persist(ctx, settings, outcome)
      op = ctx.operation
      attrs = {
        execution_id: ctx.id,
        name: op.class.name,
        trace_id: ctx.trace_id,
        status: outcome[:status].to_s,
        performed_at: Time.current
      }

      attrs.merge!(actor_fields)
      attrs[:params] = op.props_to_h if settings[:params]

      case outcome[:status]
      when :completed
        if settings[:result]
          attrs[:result] = Dex::Operation::ResultCoder.encode(outcome[:result], op.class)
        end
      when :error
        attrs[:error_code] = outcome[:code].to_s
        attrs[:error_message] = outcome[:message]
        # Details can hold objects, e.g. the original exception of a
        # rescue_from mapping. Store a JSON-safe copy.
        attrs[:error_details] = Dex::Wire::Sanitizer.call(outcome[:details])
      when :failed
        attrs[:error_code] = outcome[:exception].class.name
        attrs[:error_message] = outcome[:exception].message
      end

      OperationRecord.create!(attrs)
    end

    def actor_fields
      actor = Dex.actor or return {}
      { actor_type: actor[:type]&.to_s, actor_id: actor[:id]&.to_s }
    end
  end
end
```

If `create!` fails, `capture_outcome` reports the failure through `Dex.warn`. The caller still receives the original result or exception.

## DSL usage

Register the layer inside `:trace` on the application base class.

<!-- recipe: base -->
```ruby
class Operation < Dex::Operation
  use Layers::Recording, after: :trace
  record
end
```

To record only selected operations, enable it per class.

<!-- example: Application-specific operation -->
```ruby
class Payment::Capture < Dex::Operation
  use Layers::Recording, after: :trace
  record params: true, result: true

  prop :order_id, Integer
  # ...
end
```

A subclass can turn recording off.

<!-- example: Application-specific subclass -->
```ruby
class PageView::Track < Operation
  record false  # too noisy to record
end
```

## Pipeline position

With `after: :trace`, the layer has a trace ID and observes the outcome after `:result` runs. Guard failures, `error!`, a failed nested `call!` and mapped exceptions all count as business errors. An innermost layer would miss guard failures and see exceptions before mapping.

Dex writes the row on the current connection after the operation's transaction ends. An enclosing transaction can still roll it back. Use a separate connection or an asynchronous writer for records that must survive the caller's rollback.

## Testing

Give test operations a class name because the recording layer stores it.

<!-- recipe: test -->
```ruby
require "test_helper"

class RecordingTest < ActiveSupport::TestCase
  class Ship < Operation
    prop :order_id, Integer
    error :rejected
    guard(:on_hold, "Order is on hold") { order_id.zero? }

    def perform
      error!(:rejected, "nope") if order_id.negative?
      { order_id: order_id, status: "shipped" }
    end
  end

  test "records a successful call" do
    Ship.call!(order_id: 7)

    row = OperationRecord.last
    assert_equal "completed", row.status
    assert_equal({ "order_id" => 7 }, row.params)
    assert_equal "shipped", row.result["status"]
  end

  test "records business errors and guard failures" do
    Ship.call(order_id: -1)
    Ship.call(order_id: 0)

    assert_equal [%w[error rejected], %w[error on_hold]],
      OperationRecord.order(:id).pluck(:status, :error_code)
  end
end
```

## Choosing what to store

- **Async durability** – if the operation runs async, `capture_outcome` still fires. The row gets written in the job, not in the enqueuing request. A retried ticketed job records one row per attempt under the same `execution_id`. Combined with ticket tracking you get both – ticket for lifecycle, record for audit.
- **Result size** – `result: false` skips result serialization for operations that return large objects you don't want duplicated in the DB.
- **Per-class overrides** – `record params: false` on a specific operation disables param capture for that class only (parent-class `record` still applies its own setting).
- **Sensitive params** – `props_to_h` stores every prop. Use `record params: false`, or filter the hash in `persist`, for operations that receive secrets.
- **Timing** – add `started_at` and `completed_at` columns and set them around `next_step.call` in the layer if you want latency histograms.
- **Actor capture** – the recipe above reads `Dex.actor`. See [Tracing](/operation/tracing) for setting actor info at request/job boundaries.
