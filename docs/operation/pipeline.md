---
description: Dex::Operation middleware — inspect the execution pipeline, understand layer ordering, and add custom layers with the use DSL.
---

# Middleware

Every operation runs through a pipeline of middleware layers. Understanding the pipeline is useful for debugging, and the `use` API lets you extend it with custom behavior.

## Default pipeline

The default pipeline, from outermost to innermost:

```
trace > result > guard > lock > transaction > rescue > callbacks > perform
```

Each layer wraps everything inside it. `trace` assigns the execution ID and pushes the operation frame before anything else runs. `transaction` wraps `rescue`, `callbacks`, and `perform`. `result` converts `error!` halts into `Dex::Error` exceptions.

## Inspecting the pipeline

```ruby
Employee::Onboard.pipeline.layers
# => [
#   #<data name=:trace, layer=Dex::Layer::Trace>,
#   #<data name=:result, layer=Dex::Layer::Result>,
#   #<data name=:guard, layer=Dex::Layer::Guard>,
#   #<data name=:lock, layer=Dex::Layer::Lock>,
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
class LightweightOperation < Dex::Operation
  pipeline.remove(:guard)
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

### Execution context

The `ctx` object (`Dex::Execution`) provides:

- `ctx.operation` – the operation instance
- `ctx.id` – the execution ID (`op_...`)
- `ctx.trace_id` – the current trace ID
- `ctx.meta` – a frozen hash of call-site metadata set via `op.meta(key: value)`, survives async serialization
- `ctx.ticketed?` – `true` when the execution was enqueued with a ticket (pre-assigned `ctx.id`)

`ctx.meta` carries call-site metadata into layers. Set it before calling: `MyOp.new(...).meta(idempotency_key: "wh-123").call`. Both `DirectJob` and `TicketJob` serialize and restore meta across the job boundary. Layers read `ctx.meta` for user-defined concerns – idempotency keys, correlation IDs, priority hints.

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

## Patterns

The base `Dex::Layer` class provides building blocks for common infrastructure patterns. Here are two examples showing how to build recording and idempotency as custom layers.

### Recording layer

Persist every operation execution to a database table:

```ruby
class RecordingLayer < Dex::Layer
  module DSL
    def record(enabled = true, params: true, result: true)
      set(:record, enabled: enabled,
        params: params, result: result)
    end
  end

  def call(ctx, &next_step)
    settings = ctx.operation.class.settings_for(:record)
    return next_step.call unless settings[:enabled]

    capture_outcome(next_step) do |outcome|
      save_record(ctx, settings, outcome)
    end
  end

  private

  def save_record(ctx, settings, outcome)
    op = ctx.operation
    attrs = {
      id: ctx.id,
      name: op.class.name,
      status: outcome[:status].to_s,
      performed_at: Time.current
    }

    if settings[:params]
      attrs[:params] = op.props_to_h
    end

    if settings[:result] && outcome[:status] == :completed
      attrs[:result] = Operation::ResultCoder.encode(
        outcome[:result], op.class
      )
    end

    if outcome[:status] == :error
      attrs[:error_code] = outcome[:code].to_s
      attrs[:error_message] = outcome[:message]
    end

    OperationRecord.create!(attrs)
  end
end
```

### Idempotency layer

Run-once semantics using a scoped key:

```ruby
class IdempotencyLayer < Dex::Layer
  module DSL
    def once(*props, expires_in: nil, &block)
      set(:once, props: props, expires_in: expires_in,
        block: block)
    end
  end

  def call(ctx, &next_step)
    settings = ctx.operation.class.settings_for(:once)
    return next_step.call unless settings[:props] || settings[:block]

    key = derive_key(ctx, settings)
    record = OperationRecord.find_by(idempotency_key: key)

    if record && !expired?(record, settings)
      return replay_outcome(record, ctx.operation.class)
    end

    capture_outcome(next_step) do |outcome|
      save_with_key(ctx, key, settings, outcome)
    end
  end

  private

  def derive_key(ctx, settings)
    op = ctx.operation
    if settings[:block]
      op.instance_exec(&settings[:block])
    else
      Dex::Id.scope_key(
        op.class.name,
        **settings[:props].to_h { |p| [p, op.send(p)] }
      )
    end
  end

  def expired?(record, settings)
    return false unless settings[:expires_in]

    record.created_at < settings[:expires_in].ago
  end

  def save_with_key(ctx, key, settings, outcome)
    # Store the outcome with the idempotency key
    # ... (same shape as recording layer)
  end
end
```

Both patterns use `capture_outcome` and `replay_outcome` from the base `Dex::Layer` class. `Dex::Id.scope_key` generates deterministic, URL-safe keys from a namespace and component values – see [Stripe-Style IDs](/utilities/prefixed-ids#scope-keys).
