---
description: Dex::Operation middleware — inspect the execution pipeline, understand layer ordering, and add custom layers with the use DSL.
---

# Middleware

Every operation runs through a pipeline of middleware layers. Understanding the pipeline is useful for debugging, and the `use` API lets you extend it with custom behavior.

## Default pipeline

The default pipeline, from outermost to innermost:

```
trace > result > guard > once > lock > record > transaction > rescue > callbacks > perform
```

Each layer wraps everything inside it. `trace` assigns the execution ID and pushes the operation frame before anything else runs. `record` wraps `transaction`, `rescue`, `callbacks`, and `perform` – so all outcomes (success, error, exception) are captured regardless of transaction rollbacks.

## Inspecting the pipeline

```ruby
Employee::Onboard.pipeline.layers
# => [
#   #<data name=:trace, layer=Dex::Layer::Trace>,
#   #<data name=:result, layer=Dex::Layer::Result>,
#   #<data name=:guard, layer=Dex::Layer::Guard>,
#   #<data name=:once, layer=Dex::Layer::Once>,
#   #<data name=:lock, layer=Dex::Layer::Lock>,
#   #<data name=:record, layer=Dex::Layer::Record>,
#   #<data name=:transaction, layer=Dex::Layer::Transaction>,
#   #<data name=:rescue, layer=Dex::Layer::Rescue>,
#   #<data name=:callback, layer=Dex::Layer::Callback>
# ]
```

## Writing middleware

A layer is a class that inherits from `Dex::Layer` and defines `call(ctx, &next_step)`. Call `next_step.call` to proceed down the pipeline. This is the same pattern as Rack middleware.

### Instrumentation

A minimal layer that emits `ActiveSupport::Notifications` events, letting you hook into every operation from the outside – for logging, metrics, or APM:

```ruby
class InstrumentationLayer < Dex::Layer
  def call(ctx, &next_step)
    ActiveSupport::Notifications.instrument(
      "dex.operation",
      operation: ctx.operation.class.name
    ) { next_step.call }
  end
end

class ApplicationOperation < Dex::Operation
  use InstrumentationLayer, at: :outer
end
```

Every operation inheriting from `ApplicationOperation` now emits instrumentation events. Subscribe to them anywhere:

```ruby
ActiveSupport::Notifications.subscribe("dex.operation") do |*, payload|
  Rails.logger.info "#{payload[:operation]} finished"
end
```

### Rate limiting

A more advanced layer with a class-level DSL for configuration:

```ruby
class RateLimitLayer < Dex::Layer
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

class ApiOperation < Dex::Operation
  use RateLimitLayer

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
use MyLayer, as: :rate_limit
```

## Removing middleware

Pipeline layers can be removed by name:

```ruby
class NoRecordOperation < Dex::Operation
  pipeline.remove(:record)
end
```

## How layers work

Each layer receives a context (`ctx`) and a block (`next_step`). Call `next_step.call` to continue execution. If it doesn't call `next_step`, the inner layers – including `perform` – are never called.

```ruby
class MyLayer < Dex::Layer
  def call(ctx, &next_step)
    # before logic
    next_step.call
    # after logic
  end
end
```

The `ctx` is a `Dex::Execution` object with `ctx.operation` (the operation instance) and `ctx.id` (the execution ID). Layers are instantiated fresh for each execution – no shared state across calls.

## Layer anatomy

A layer can have up to four parts:

```ruby
class MetricsLayer < Dex::Layer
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
```

`use` wires them automatically: extends `DSL`, includes `InstanceMethods`, and registers the layer class in the pipeline. `explain` is called by the introspection system at runtime.
