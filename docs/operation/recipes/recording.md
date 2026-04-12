---
description: Dex::Operation recipe — persist every operation execution to a database table. Params, result, error, and timing for audit and replay.
---

# Outcome Recording

## What it does

Writes a row to a database table for every operation execution – params, outcome, error details, timestamps. Every successful call, every business error, every crash gets a permanent trail.

Uses `capture_outcome` from `Dex::Layer` to observe (but not intercept) the pipeline outcome.

## When to reach for it

- **Audit trail** – regulatory or compliance requirements ("show me every time we ran `Payment::Capture`").
- **Debugging production incidents** – replay a failed call with its exact inputs and see what the outcome was.
- **Analytics on operational events** – count, time, and aggregate business actions without reaching into the domain model.
- **Customer support** – "what did we do when user 123 hit the retry button three times yesterday?"

## Ticket vs record

Dexkit ships [async ticket tracking](/operation/async) via `Dex.configure { |c| c.ticket_class = ... }`. That persists async executions for lifecycle polling and `wait`/`wait!`. The recording layer here persists *all* operations synchronous or async, whether or not ticket tracking is enabled. The two can coexist – a recorded synchronous call gets one row in `operation_records`; a recorded async call gets one row in `operation_records` *and* one in `operation_tickets`.

If you only need async status tracking, use ticket tracking. If you need a full audit trail across every operation, use the recording recipe.

## The schema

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

add_index :operation_records, :execution_id, unique: true
add_index :operation_records, :name
add_index :operation_records, :trace_id
add_index :operation_records, [:actor_type, :actor_id]
```

```ruby
class OperationRecord < ApplicationRecord
end
```

## The layer

```ruby
# app/operation_layers/recording.rb
module MyApp
  class Recording < Dex::Layer
    module DSL
      def record(enabled = true, params: true, result: true)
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
          attrs[:result] = Dex::Operation::ResultCoder.encode(
            outcome[:result], op.class
          )
        end
      when :error
        attrs[:error_code] = outcome[:code].to_s
        attrs[:error_message] = outcome[:message]
        attrs[:error_details] = outcome[:details]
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

`capture_outcome` re-raises whatever the inner pipeline produced after the block finishes, so the operation's caller sees the same `Ok`/`Err`/exception it would have seen without the layer.

## DSL usage

Wire globally:

```ruby
class ApplicationOperation < Dex::Operation
  use MyApp::Recording
  record
end
```

Or selectively:

```ruby
class Payment::Capture < Dex::Operation
  use MyApp::Recording
  record params: true, result: true

  prop :order_id, Integer
  # ...
end
```

Turn off for a specific subclass:

```ruby
class PageView::Track < ApplicationOperation
  record false  # too noisy to record
end
```

## Testing

```ruby
require "test_helper"

class RecordingTest < Minitest::Test
  def setup
    setup_test_database
    OperationRecord.delete_all
  end

  def test_records_successful_call
    op = Class.new(Dex::Operation) do
      use MyApp::Recording
      record
      prop :order_id, Integer
      def perform = { order_id: order_id, status: "shipped" }
    end

    op.call!(order_id: 7)

    row = OperationRecord.last
    assert_equal "completed", row.status
    assert_equal({ "order_id" => 7 }, row.params)
    assert_equal "shipped", row.result["status"]
  end

  def test_records_business_error
    op = Class.new(Dex::Operation) do
      use MyApp::Recording
      record
      error :rejected
      def perform = error!(:rejected, "nope")
    end

    op.call  # Err, does not raise

    row = OperationRecord.last
    assert_equal "error", row.status
    assert_equal "rejected", row.error_code
    assert_equal "nope", row.error_message
  end
end
```

## Pipeline position

Default placement (innermost) is fine – the layer observes the final outcome. If you want params and result serialization to see values that a later-installed layer might transform, position the recording layer *outside* that layer with `after: :the_other_layer`.

## Variations / notes

- **Async durability** – if the operation runs async, `capture_outcome` still fires. The row gets written in the job, not in the enqueuing request. Combined with ticket tracking you get two rows – ticket for lifecycle, record for audit.
- **Result size** – `result: false` skips result serialization for operations that return large objects you don't want duplicated in the DB.
- **Per-class overrides** – `record params: false` on a specific operation disables param capture for that class only (parent-class `record` still applies its own setting).
- **Timing** – add `started_at` and `completed_at` columns and set them around `next_step.call` in the layer if you want latency histograms.
- **Actor capture** – the recipe above reads `Dex.actor`. See [Tracing](/operation/tracing) for setting actor info at request/job boundaries.
