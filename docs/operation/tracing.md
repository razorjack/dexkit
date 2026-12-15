---
description: "Dex::Trace connects nested operations, handlers and background jobs. Read the current call stack and identify who started the work."
---

# Tracing

When checkout calls a payment operation, both calls share a trace ID. Each call also has its own execution ID. Use the trace ID to find related work in logs and the execution ID to identify a specific attempt.

## How it works

The default trace layer starts a trace if needed and pushes an operation frame before the other layers run. A nested call adds another frame. Dex removes each frame when the call returns or raises.

## Current identity and trace history

`Dex.with_actor` sets the principal that [authorization](/operation/authorization) checks in the current fiber. Dex also records that actor in the trace. Restoring a saved trace in a worker lets you see who started the work. To run as that user, the worker must separately [load the principal](/operation/async#identity-transport).

## Starting a trace

Start a trace around a controller action, middleware call or job to group several operations.

```ruby
class ApplicationController < ActionController::Base
  around_action :dex_boundary

  private

  def dex_boundary(&block)
    Dex.with_actor(current_user) do
      Dex::Trace.start(trace_id: request.request_id, &block)
    end
  end
end
```

Each nested operation and handler adds a frame. Events capture the same `trace_id` in their metadata. `Dex::Trace.start` accepts an optional `trace_id:`. Set the actor separately with `Dex.with_actor`. The following table shows example actor types.

| Type | Who | Example |
|---|---|---|
| `:user` | Authenticated human | `Dex.with_actor(current_user)` |
| `:admin` | Privileged human | `Dex.with_actor(admin)` |
| `:agent` | AI / LLM agent | `{ type: :agent, name: "support-bot" }` |
| `:api_key` | External API consumer | `Dex.with_actor(api_key)` |
| `:webhook` | Inbound webhook | `{ type: :webhook, source: "stripe" }` |
| `:system` | Background / cron | `Dex.system("nightly_cleanup")` |

Use `Dex.system` for jobs that run on behalf of the application.

```ruby
Dex.with_actor(Dex.system("nightly_cleanup")) do
  Order::Cleanup.new.call
end

Dex.system               # => { type: "system" }
Dex.system("payroll")    # => { type: "system", id: "payroll" }
```

A new trace includes any actors already set in the fiber. Calling `start` inside an existing trace suspends the outer trace until the block exits.

## Reading the trace

Inside `perform`, use these methods to inspect the current call.

```ruby
class Order::Place < Dex::Operation
  def perform
    Dex::Trace.trace_id     # => "tr_..." or external ID
    Dex::Trace.current_id   # => "op_..." (this operation's ID)
    Dex::Trace.current      # => [Frame::Actor, Frame::Operation, ...]
    Dex::Trace.to_s
    # => "user:123 > Order::Validate(op_2nFg7K)
    #     > Order::Place(op_3kPm8N)"

    Dex.actor               # => { type: "user", id: "123" } or nil
  end
end
```

`Dex.principal` returns the current object. `Dex.actor` returns its frozen descriptor or `nil`. Operations also have private `principal` and `actor` readers.

Read the actor frames from `Dex::Trace` when you need the history.

```ruby
Dex::Trace.initiator       # first actor frame – who started this trace
Dex::Trace.current_actor   # innermost actor frame – most recent authority
```

Both methods return a `Dex::Trace::Frame::Actor` or `nil`.

For the current actor, use `Dex.actor`.

```ruby
class Order::Place < Dex::Operation
  def perform
    Order.create!(
      product: product,
      placed_by_type: Dex.actor&.dig(:type),
      placed_by_id: Dex.actor&.dig(:id)
    )
  end
end
```

## ID format

Each prefix identifies the kind of ID.

| Prefix | Type | Length |
|---|---|---|
| `op_` | Operation execution | 23 chars |
| `ev_` | Event instance | 23 chars |
| `hd_` | Handler execution | 23 chars |
| `tr_` | Trace (correlation) | 23 chars |

[Prefixed IDs](/utilities/prefixed-ids) encode time in milliseconds. Bytewise sorting within one prefix gives approximate creation order. The random suffix decides the order within a millisecond, and clocks on different hosts can disagree.

## Async propagation

Dex stores the current trace in the job arguments. The worker restores it before calling the operation.

```ruby
class Order::Place < Dex::Operation
  def perform
    order = Order.create!(product: product)
    Order::SendConfirmation.new(order_id: order.id).async.call
    order
  end
end

# When the job runs (possibly minutes later, different process):
# Order::SendConfirmation's trace includes the
# original actor frame and Order::Place frame.
# Same trace_id, same actor history.
```

The worker needs a [principal loader](/operation/async#identity-transport) to restore the caller's identity.

## Actor patterns

Add details to the actor descriptor with extra keyword arguments. They cannot replace the derived `type` and `id`.

### Admin impersonation

Choose the principal whose permissions should apply. Record the other participant as metadata.

```ruby
# "Which admin actions should we review?" – admin is actor
Dex.with_actor(admin, on_behalf_of: customer.id) do
  Dex.with_context(current_customer: customer) do
    Order::Place.new(product: product, customer: customer, quantity: 1).call
  end
end

# "What happened on my account?" – user is actor
Dex.with_actor(customer, impersonated_by: admin.id) do
  Order::Place.new(product: product, customer: customer, quantity: 1).call
end
```

### AI agents

For a chatbot acting on a user's request, pass the user as the principal and record the bot in `via`.

```ruby
# User-initiated, agent-assisted
Dex.with_actor(user, via: "support-bot") do
  Order::Place.new(product: product).call
end
```

Other interfaces can use the same field.

```ruby
Dex.with_actor(user)                       # web (direct)
Dex.with_actor(user, via: "support-bot")   # chatbot
Dex.with_actor(user, via: "zapier")        # integration
Dex.with_actor(user, via: "ios")           # mobile app
```

If an agent acts independently, give it its own identity and permissions.

```ruby
Dex.with_actor({ type: :agent, name: "content-writer" }) do
  Content::Generate.new(topic: topic).call
end
```

### Background jobs

```ruby
class ApplicationJob < ActiveJob::Base
  around_perform do |job, block|
    Dex.with_actor(Dex.system(job.class.name), &block)
  end
end
```

## External frames

Add a `Dex::Trace::Frame::External` to identify a third-party API call, webhook or scheduled batch in the trace.

```ruby
frame = Dex::Trace::Frame::External.new(
  id: Dex::Id.generate("ext_"),
  kind: "webhook",
  target: "stripe.charge",
  duration_ms: nil
)

Dex::Trace.with_frame(frame) do
  StripeApi.create_charge(amount: 1000)
end
```

Choose strings for `kind` and `target` that help you find related calls in logs.

```ruby
Dex::Trace.to_s
# => "user:42 > Order::Charge(op_3kPm8N) > stripe.charge [webhook]"
```

Populate `duration_ms` when you know it – the frame's `to_s` will include it.

External frames serialize through `Dex::Trace.dump` and restore through `Dex::Trace.restore`, so they propagate across async boundaries just like operation and handler frames.

`with_frame` also accepts `trace_id:` – when no trace is active, the frame auto-starts one seeded with that id, so a boundary frame can continue a trace id carried by an incoming payload. Ignored when a trace is already running.

```ruby
Dex::Trace.with_frame(frame, trace_id: payload["trace_id"]) do
  handle(payload)
end
```

## PaperTrail integration

```ruby
# config/initializers/paper_trail.rb
PaperTrail.config.whodunnit_callable = -> { Dex::Trace.to_s.presence }

# Later:
version.whodunnit
# => "user:42 > Order::Place(op_3kPm8N) > Order::Charge(op_5kRo0N)"
```
