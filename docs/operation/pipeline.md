---
description: "Dex::Operation runs each call through ordered layers. Add middleware, choose its position and observe or replay a result."
---

# Middleware

Use a layer when you need to run code around an operation, for example to measure its duration or limit how often a caller can run it.

## Default pipeline

Dex checks authorization before entering the pipeline. The default layers run from left to right.

```
trace > result > guard > transaction > rescue > callbacks > perform
```

Each layer wraps the steps to its right. The transaction covers exception mapping, callbacks and `perform`. The result layer handles business errors and checks the success type after the transaction ends.

## Inspecting the pipeline

```ruby
Employee::Onboard.pipeline.layers
# => [
#   #<data name=:trace, layer=Dex::Layer::Trace>,
#   #<data name=:result, layer=Dex::Layer::Result>,
#   #<data name=:guard, layer=Dex::Layer::Guard>,
#   #<data name=:transaction, layer=Dex::Layer::Transaction>,
#   #<data name=:rescue, layer=Dex::Layer::Rescue>,
#   #<data name=:callback, layer=Dex::Layer::Callback>
# ]
```

## Writing middleware

Subclass `Dex::Layer` and implement `call(ctx, &next_step)`. Call `next_step.call` to run the remaining layers.

### Where layers live

In a Rails app, a class named `Layers::RateLimit` can live in `app/lib/layers/rate_limit.rb`. Keep configuration shared by operations on their base class.

### Instrumentation

This layer reports the duration of a call through `ActiveSupport::Notifications`.

```ruby
# app/lib/layers/instrumentation.rb
module Layers
  class Instrumentation < Dex::Layer
    def call(ctx, &next_step)
      ActiveSupport::Notifications.instrument(
        "dex.operation",
        operation: ctx.operation.class.name
      ) { next_step.call }
    end
  end
end

# app/operations/operation.rb
class Operation < Dex::Operation
  use Layers::Instrumentation, at: :outer
end
```

Subscribe to the notification to collect timings from operations that inherit this layer.

```ruby
ActiveSupport::Notifications.subscribe("dex.operation") do |*, payload|
  Rails.logger.info "#{payload[:operation]} finished"
end
```

### Rate limiting

A rate limit may differ by operation. Define a class method in `DSL` to configure it.

```ruby
# app/lib/layers/rate_limit.rb
module Layers
  class RateLimit < Dex::Layer
    module DSL
      def rate_limit(key, max:, period:)
        set(:rate_limit, key: key, max: max, period: period)
      end
    end

    def call(ctx, &next_step)
      settings = ctx.operation.class.settings_for(:rate_limit)
      return next_step.call unless settings[:key]

      if RateLimiter.exceeded?(settings[:key])
        ctx.operation.send(:error!, :rate_limited)
      else
        next_step.call
      end
    end
  end
end

class Api::Fetch < Dex::Operation
  use Layers::RateLimit

  rate_limit "api", max: 100, period: 1.minute

  def perform
    # ...
  end
end
```

The `DSL` module is automatically extended onto the operation class when you call `use`. The `InstanceMethods` module (if defined) is included.

## Positioning middleware

Dex inserts each layer just before `perform` unless you specify another position.

```ruby
# Outermost layer, after authorization
use MyLayer, at: :outer

# At the innermost position (closest to perform)
use MyLayer, at: :inner

# Before a specific step
use MyLayer, before: :transaction

# After a specific step
use MyLayer, after: :rescue
```

## Explicit naming

Dex derives a snake_case name from the class name. Override it with `as:`.

```ruby
use Layers::Telemetry, as: :rate_limit
```

`before:`, `after:` and `remove` refer to layers by name. Repeating a name raises `ArgumentError`. To use a layer twice, give each registration a distinct `as:` value.

## Removing middleware

Remove a layer by name with `pipeline.remove`.

```ruby
class PublicRead < Dex::Operation
  pipeline.remove(:guard)
end
```

## How layers work

Each layer receives a context (`ctx`) and a block (`next_step`). Call `next_step.call` to continue execution. If it doesn't call `next_step`, the inner layers – including `perform` – are never called.

```ruby
module Layers
  class Audit < Dex::Layer
    def call(ctx, &next_step)
      # before logic
      next_step.call
      # after logic
    end
  end
end
```

The `ctx` is a `Dex::Execution` object with `ctx.operation` (the operation instance) and `ctx.id` (the execution ID). Layers are instantiated fresh for each execution – no shared state across calls.

## Layer anatomy

A layer can define up to four parts.

```ruby
module Layers
  class Metrics < Dex::Layer
    # 1. DSL – class-level declarations, extended onto Operation
    module DSL
      def metrics(enabled = true, tags: [])
        set(:metrics, enabled: enabled, tags: tags)
      end
    end

    # 2. InstanceMethods – user-facing methods, included into Operation
    # module InstanceMethods
    #   def add_metric_tag(tag) ...
    # end

    # 3. Runtime – wraps execution
    def call(ctx, &next_step)
      settings = ctx.operation.class.settings_for(:metrics)
      return next_step.call unless settings[:enabled]

      StatsD.measure("op.#{ctx.operation.class.name}") do
        next_step.call
      end
    end

    # 4. Introspection – shows up in explain output
    def explain(ctx)
      s = ctx.operation.class.settings_for(:metrics)
      s[:enabled] ? { enabled: true, tags: s[:tags] } : nil
    end
  end
end
```

When you call `use`, Dex extends the operation class with `DSL`, includes `InstanceMethods` when present and registers the layer.

### Execution context

The `Dex::Execution` object supplies the following values.

- `ctx.operation` – the operation instance
- `ctx.id` – the execution ID (`op_...`)
- `ctx.trace_id` – the current trace ID
- `ctx.meta` – a frozen snapshot of the call's metadata

Set metadata before the call, for example `Order::Place.new(...).meta(idempotency_key: "wh-123").call`. Both job types serialize and restore it.

Inside `perform`, `meta` returns the instance's live hash. Changes persist across calls on the same instance. Dex copies hashes, arrays and strings for `ctx.meta` at the start of each call, so later changes to those entries don't affect the current snapshot.

### Capturing outcomes

Use `capture_outcome` to record a success, a business error or an exception while preserving the original outcome.

```ruby
def call(ctx, &next_step)
  capture_outcome(next_step) do |outcome|
    case outcome[:status]
    when :completed
      log_success(ctx, outcome[:result])
    when :error
      log_error(ctx, outcome[:code], outcome[:message])
    when :failed
      log_crash(ctx, outcome[:exception])
    end
  end
end
```

The status determines which fields the outcome includes.

| Status | Keys |
|---|---|
| `:completed` | `result` |
| `:error` | `code`, `message`, `details` |
| `:failed` | `exception` |

When the observer finishes, Dex propagates the original return value, halt or exception. Both `error!` and a raised `Dex::Error` count as `:error`.

Position matters for `rescue_from`. Inside the rescue layer, the observer sees the original exception as `:failed`. Outside it, the observer sees the mapped business error as `:error`.

### Replaying outcomes

Use `replay_outcome` to return a previously stored result or raise a stored business error.

```ruby
def call(ctx, &next_step)
  record = find_record(ctx)
  return replay_outcome(record, ctx.operation.class) if record&.terminal?

  next_step.call
end
```

For `completed`, Dex decodes the result using the declared success type when available. For `error`, it raises a reconstructed `Dex::Error`. Other statuses raise `ArgumentError`. Decide how to handle them before calling `replay_outcome`.

See [Operation recipes](/operation/recipes/) for layers that use these helpers to record calls, prevent concurrent writes or replay a previous result.
