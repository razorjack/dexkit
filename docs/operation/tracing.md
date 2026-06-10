---
description: Dex::Operation tracing — automatic trace IDs, operation IDs, parent chains, actor tracking, and propagation across async boundaries.
---

# Tracing

Every operation automatically gets a unique execution ID and participates in a fiber-local trace stack. No opt-in needed – tracing is always on.

## How it works

When an operation runs, `Layer::Trace` (the outermost pipeline layer):

1. Generates a Stripe-style execution ID (`op_...`)
2. Auto-starts a trace if none exists (generates a `tr_...` trace ID)
3. Pushes a frame onto the trace stack
4. Runs the pipeline
5. Pops the frame on exit

Nested operations share the same trace. The trace stack captures the full call chain.

## Starting a trace

In a controller, middleware, or job wrapper, seed the trace with actor info:

```ruby
class ApplicationController < ActionController::Base
  around_action :dex_trace

  private

  def dex_trace(&block)
    Dex::Trace.start(
      actor: { type: :user, id: current_user.id },
      trace_id: request.request_id,
      &block
    )
  end
end
```

Everything inside the block shares the same `trace_id`. Operations push `:operation` frames, handlers push `:handler` frames, and events capture the current `trace_id` in their metadata.

The `actor` hash requires a `type` key – Dex doesn't interpret the contents beyond that. Common actor types:

| Type | Who | Example |
|---|---|---|
| `:user` | Authenticated human | `{ type: :user, id: 42 }` |
| `:admin` | Privileged human | `{ type: :admin, id: 5 }` |
| `:agent` | AI / LLM agent | `{ type: :agent, name: "support-bot" }` |
| `:api_key` | External API consumer | `{ type: :api_key, id: "key_live_abc" }` |
| `:webhook` | Inbound webhook | `{ type: :webhook, source: "stripe" }` |
| `:system` | Background / cron | `{ type: :system, name: "nightly_cleanup" }` |

These are conventions, not enforced types. Use whatever makes sense for your app.

`Dex.system` is a convenience helper for background jobs and cron:

```ruby
Dex::Trace.start(actor: Dex.system("nightly_cleanup")) do
  Order::Cleanup.new.call
end

Dex.system               # => { type: :system }
Dex.system("payroll")    # => { type: :system, name: "payroll" }
```

If an operation runs outside a `Dex::Trace.start` block, a trace starts automatically with no actor. Tracing works even without explicit setup – it just lacks an actor root.

`Dex::Trace.start` is designed for the outermost boundary. If called inside an existing trace, the outer trace is suspended for the duration of the block and restored afterward – the inner block gets a fresh trace.

## Reading the trace

Inside `perform` or any code within the trace:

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

`Dex.actor` returns the actor hash in the same shape you passed in (with string values), or `nil` when no actor was set. It's the complement to `Dex.context` – same level of abstraction, no need to know about `Dex::Trace`.

Use `Dex.actor` when you need to write actor info into your own domain models:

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

Stripe-style prefixed IDs with embedded timestamp for sortability:

| Prefix | Type | Length |
|---|---|---|
| `op_` | Operation execution | 23 chars |
| `ev_` | Event instance | 23 chars |
| `hd_` | Handler execution | 23 chars |
| `tr_` | Trace (correlation) | 23 chars |

Base58 encoded (Bitcoin alphabet). Time-ordered within the same prefix – `ORDER BY id` gives chronological order.

## Async propagation

Trace context is automatically serialized into async job payloads and restored when the job runs. Background operations become continuations of the original trace:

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
# original actor and Order::Place frame.
# Same trace_id, same actor.
```

## Actor patterns

The actor hash is opaque – Dex stores what you pass. These patterns cover the most common scenarios:

### Admin impersonation

Who is the actor – the admin or the impersonated user? It depends on what your audit trail needs to answer:

```ruby
# "Which admin actions should we review?" – admin is actor
actor = {
  type: :admin, id: admin.id,
  on_behalf_of: customer.id
}
Dex::Trace.start(actor: actor) do
  Dex.with_context(current_customer: customer) do
    Order::Place.new(product: product, customer: customer, quantity: 1).call
  end
end

# "What happened on my account?" – user is actor
actor = {
  type: :user, id: customer.id,
  impersonated_by: admin.id
}
Dex::Trace.start(actor: actor) do
  Order::Place.new(product: product, customer: customer, quantity: 1).call
end
```

Neither is universally correct. Pick one and be consistent.

### AI agents

When a user asks a chatbot to perform an action, the user is still the actor – the agent is the channel:

```ruby
# User-initiated, agent-assisted
Dex::Trace.start(actor: { type: :user, id: user.id, via: "support-bot" }) do
  Order::Place.new(product: product).call
end
```

`via` captures how the action happened – works for any mechanism, not just AI:

```ruby
{ type: :user, id: 42 }                          # web (direct)
{ type: :user, id: 42, via: "support-bot" }       # chatbot
{ type: :user, id: 42, via: "zapier" }            # integration
{ type: :user, id: 42, via: "ios" }               # mobile app
```

Use `:agent` when there's no human in the loop – autonomous agents acting on policy:

```ruby
Dex::Trace.start(actor: { type: :agent, name: "content-writer" }) do
  Content::Generate.new(topic: topic).call
end
```

### Background jobs

```ruby
class ApplicationJob < ActiveJob::Base
  around_perform do |job, block|
    Dex::Trace.start(actor: Dex.system(job.class.name), &block)
  end
end
```

## External frames

`Dex::Trace::Frame::External` is a generic boundary frame for "we crossed an opaque edge" – webhook entry points, scheduled job batches, third-party API calls. Push one onto the trace when your code calls something whose insides you don't own, and the trace string shows where the boundary was and how long it took.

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

`kind` and `target` are user-assigned strings – dexkit doesn't interpret them. Pick whatever makes your trace strings readable:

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
