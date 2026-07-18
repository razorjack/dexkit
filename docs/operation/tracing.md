---
description: Dex::Operation tracing — automatic trace IDs, operation IDs, parent chains, actor history, and propagation across async boundaries.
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

## Identity and trace are separate

Two related but distinct things live in fiber-local state:

- **Identity** – on whose authority code runs *now*. Installed with `Dex.with_actor(principal) { }`, read via `Dex.principal` and `Dex.actor`. This is authority – it feeds [Authorization](/operation/authorization).
- **Trace** – what happened: the forensic history of frames. Started explicitly with `Dex::Trace.start` or auto-started by the first operation. Actor frames in the trace record *who was acting when*, but they never confer authority.

`Dex.with_actor` mirrors the installed identity into the trace as an actor frame, so history stays complete. The reverse never happens: restoring a trace (e.g. in a worker) restores history only – `Dex.principal` stays `nil`. History never becomes authority.

## Starting a trace

In a controller, middleware, or job wrapper, install the identity and seed the trace:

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

Everything inside the block shares the same `trace_id`. Operations push `:operation` frames, handlers push `:handler` frames, and events capture the current `trace_id` in their metadata. A trace started (or auto-started) under an installed identity captures the identity stack as its initial actor frames.

`Dex::Trace.start` takes only `trace_id:` – actors are installed via `Dex.with_actor`, never through `Trace`. `Dex.with_actor` accepts a live object (a `User` derives `{ type: "user", id: "42" }`), a hash with at least `:type`, or anything implementing `to_dex_actor` – see [Authorization](/operation/authorization) for the descriptor rules. Common actor types:

| Type | Who | Example |
|---|---|---|
| `:user` | Authenticated human | `Dex.with_actor(current_user)` |
| `:admin` | Privileged human | `Dex.with_actor(admin)` |
| `:agent` | AI / LLM agent | `{ type: :agent, name: "support-bot" }` |
| `:api_key` | External API consumer | `Dex.with_actor(api_key)` |
| `:webhook` | Inbound webhook | `{ type: :webhook, source: "stripe" }` |
| `:system` | Background / cron | `Dex.system("nightly_cleanup")` |

These are conventions, not enforced types. Use whatever makes sense for your app.

`Dex.system` is a convenience helper for background jobs and cron:

```ruby
Dex.with_actor(Dex.system("nightly_cleanup")) do
  Order::Cleanup.new.call
end

Dex.system               # => { type: "system" }
Dex.system("payroll")    # => { type: "system", id: "payroll" }
```

If an operation runs outside a `Dex::Trace.start` block, a trace starts automatically – seeded with the installed identity as actor frames if one exists, without an actor root otherwise. Tracing works even without explicit setup.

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

`Dex.actor` returns the canonical descriptor of the innermost identity installed by `Dex.with_actor` – a deep-frozen, symbol-keyed hash with String `type`/`id` – or `nil` when no identity is installed. It reads from the identity stack, not from the trace. `Dex.principal` returns the live object itself. Both are also available as private `principal` / `actor` readers inside `perform`.

For the forensic view, `Dex::Trace` exposes the actor *history*:

```ruby
Dex::Trace.initiator       # first actor frame – who started this trace
Dex::Trace.current_actor   # innermost actor frame – most recent authority
```

Both return `Dex::Trace::Frame::Actor` frames (or `nil`). They answer "who was acting" for audit trails and logs – never "who may act". Authority questions always go through `Dex.principal` / `Dex.actor`.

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
# original actor frame and Order::Place frame.
# Same trace_id, same actor history.
```

Restored frames are history, not authority – `Dex.principal` is `nil` in the worker unless identity is restored through the separate envelope mechanism. See [Async identity transport](/operation/async#identity-transport) and [Authorization](/operation/authorization).

## Actor patterns

`Dex.with_actor` accepts extra keyword metadata that merges into the descriptor (it can never override the derived `type` and `id`). These patterns cover the most common scenarios:

### Admin impersonation

Who is the actor – the admin or the impersonated user? It depends on what your audit trail needs to answer:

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

Neither is universally correct. Pick one and be consistent. Remember the choice also decides whose authority [authorization](/operation/authorization) evaluates.

### AI agents

When a user asks a chatbot to perform an action, the user is still the actor – the agent is the channel:

```ruby
# User-initiated, agent-assisted
Dex.with_actor(user, via: "support-bot") do
  Order::Place.new(product: product).call
end
```

`via` captures how the action happened – works for any mechanism, not just AI:

```ruby
Dex.with_actor(user)                       # web (direct)
Dex.with_actor(user, via: "support-bot")   # chatbot
Dex.with_actor(user, via: "zapier")        # integration
Dex.with_actor(user, via: "ios")           # mobile app
```

Use `:agent` when there's no human in the loop – autonomous agents acting on policy:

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
