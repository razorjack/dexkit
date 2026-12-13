---
description: Dex::Operation middleware — inspect the execution pipeline, understand layer ordering, and add custom layers with the use DSL.
---

# Middleware

Every operation runs through a pipeline of middleware layers. Understanding the pipeline is useful for debugging, and the `use` API lets you extend it with custom behavior.

## Default pipeline

The default pipeline, from outermost to innermost:

```
trace > result > guard > transaction > rescue > callbacks > perform
```

Each layer wraps everything inside it. `trace` assigns the execution ID and pushes the operation frame before anything else runs. `transaction` wraps `rescue`, `callbacks`, and `perform`. `result` converts `error!` halts into `Dex::Error` exceptions.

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

A layer is a class that inherits from `Dex::Layer` and defines `call(ctx, &next_step)`. Call `next_step.call` to proceed down the pipeline. This is the same pattern as Rack middleware.

### Where layers live

Custom layers are app-specific plumbing, not portable library code – they close over your AR models, `Rails.logger`, and gem-specific APIs. The canonical home is `app/lib/layers/`, namespaced under `Layers::`. Zeitwerk autoloads `app/lib/` out of the box, and the `Layers::` qualifier tells a reader "this is pipeline wiring" at a glance.

### Instrumentation

A minimal layer that emits `ActiveSupport::Notifications` events, letting you hook into every operation from the outside – for logging, metrics, or APM:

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

Every operation inheriting from `Operation` now emits instrumentation events. Subscribe to them anywhere:

```ruby
ActiveSupport::Notifications.subscribe("dex.operation") do |*, payload|
  Rails.logger.info "#{payload[:operation]} finished"
end
```

### Rate limiting

A more advanced layer with a class-level DSL for configuration:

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

By default, new layers are added at the inner end of the pipeline (just before `perform`). You can control placement:

```ruby
# At the outermost position (before everything)
use MyLayer, at: :outer

# At the innermost position (closest to perform)
use MyLayer, at: :inner

# Before a specific step
use MyLayer, before: :transaction

# After a specific step
use MyLayer, after: :rescue
```

## Explicit naming

Layer names are derived from the class name (converting `CamelCase` to `snake_case`). Override with `as:`:

```ruby
use Layers::Telemetry, as: :rate_limit
```

Step names must be unique within a pipeline, because `before:`, `after:`, and `remove` refer to them. Adding a second step under an existing name raises `ArgumentError`; pass a distinct `as:` to use the same layer class twice.

## Removing middleware

Pipeline layers can be removed by name:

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

A layer can have up to four parts:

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

`use` wires them automatically: extends `DSL`, includes `InstanceMethods`, and registers the layer class in the pipeline. `explain` is called by the introspection system at runtime.

### Execution context

The `ctx` object (`Dex::Execution`) provides:

- `ctx.operation` – the operation instance
- `ctx.id` – the execution ID (`op_...`)
- `ctx.trace_id` – the current trace ID
- `ctx.meta` – a frozen hash of call-site metadata set via `op.meta(key: value)`, survives async serialization

`ctx.meta` carries call-site metadata into layers. Set it before calling: `MyOp.new(...).meta(idempotency_key: "wh-123").call`. Both `DirectJob` and `TicketJob` serialize and restore meta across the job boundary. Layers read `ctx.meta` for user-defined concerns – idempotency keys, correlation IDs, priority hints.

Inside `perform`, `meta` with no arguments returns the live meta hash, so the operation can read (`meta[:idempotency_key]`) or mutate (`meta[:key] = v`) its own metadata. Meta persists across repeat calls on the same instance. `ctx.meta` is a frozen deep-copied snapshot taken at call start, so mutating `meta` during `perform` doesn't change what layers already saw.

### Capturing outcomes

`Dex::Layer` provides `capture_outcome` – a helper that intercepts the result of the inner pipeline (success, business error, or exception), yields it to a block, then re-propagates normally:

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

The outcome hash has one of three shapes:

| Status | Keys |
|---|---|
| `:completed` | `result` |
| `:error` | `code`, `message`, `details` |
| `:failed` | `exception` |

After the observer block runs, `capture_outcome` re-raises exceptions and re-throws halts – the outer pipeline sees exactly the same outcome as if the layer wasn't there.

A business error is `:error` however it reaches the layer. Below `:result` it arrives as a thrown `error!` halt; above `:result`, from a nested `call!`, or from a `rescue_from` conversion it arrives as a raised `Dex::Error`. In both cases `message` falls back to the code as a string when no message was given, and the original halt or exception object propagates unchanged.

The outcome reflects what is visible at the layer's position. An exception that `rescue_from` converts is `:failed` for a layer placed `at: :inner` (below `:rescue`), because the conversion has not happened yet, and `:error` for any layer above `:rescue`. Every other exception is `:failed`.

### Replaying outcomes

`replay_outcome` reads a stored record and re-injects its result into the pipeline. It handles two terminal states:

```ruby
def call(ctx, &next_step)
  record = find_record(ctx)
  return replay_outcome(record, ctx.operation.class) if record&.terminal?

  next_step.call
end
```

For `completed` records, it decodes and returns the result (using `ResultCoder` for type-safe round-trips when `success Type` is declared). For `error` records, it raises the reconstructed `Dex::Error`. Non-terminal states (`pending`, `running`, `failed`) raise `ArgumentError` – handle those explicitly in your layer logic.

## More recipes

Copy-ready layers that build on these primitives live in [Operation Recipes](/operation/recipes/):

- [Advisory Locking](/operation/recipes/advisory-lock) – serialize concurrent calls with database advisory locks.
- [Idempotency](/operation/recipes/idempotency) – run-once semantics: claim a scoped key before running, replay the original outcome.
- [Outcome Recording](/operation/recipes/recording) – persist every execution for audit, debugging, or analytics.
