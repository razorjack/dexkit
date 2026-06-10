---
description: Dex::Event publishing – publishers emit events without picking an execution mode; each handler runs in its own declared mode.
---

# Publishing Events

## Class-level publish

The most common way to publish:

```ruby
Order::Placed.publish(order_id: 1, total: 99.99)
```

## Instance-level publish

Create the event first, then publish:

```ruby
event = Order::Placed.new(order_id: 1, total: 99.99)
event.publish
```

Useful when you need the event object first (for example, to pass it as `caused_by:`).

Both forms return the event, so you can grab its `id` or pass it as `caused_by:` to a follow-up event:

```ruby
placed = Order::Placed.publish(order_id: 1, total: 99.99)
Shipment::Reserved.publish(order_id: 1, caused_by: placed)
```

## Publishers don't pick the execution mode

A publisher never decides how its subscribers run. Each handler class declares its own execution mode – `inline` or `async` – and one publish call can fan out to multiple handlers running in different contexts. See [Handling Events](./handling) for the mode DSL.

## Caused by

Link an event to its cause:

```ruby
order_event = Order::Placed.new(order_id: 1, total: 99.99)
Shipment::Reserved.publish(order_id: 1, caused_by: order_event)
```

The child event's `caused_by_id` is set to the parent's `id`, and they share the same `trace_id`. When an event is published inside a handler, Dex sets the cause automatically from the handler's event. See [Tracing](./tracing) for details.

## Context

Events support the same `context` DSL as operations. Context-mapped props are resolved when the event is **constructed** – publish time for `Order::Placed.publish(...)`, `new` time for a prebuilt event – and stored as regular props on the event. Handlers don't need ambient context because the event carries everything:

```ruby
class Order::Placed < Dex::Event
  prop :order_id, Integer
  prop :customer, _Ref(Customer)
  context customer: :current_customer
end

# Inside a Dex.with_context block, customer is auto-filled:
Dex.with_context(current_customer: customer) do
  Order::Placed.publish(order_id: 1)
end

# Or pass explicitly – no context needed:
Order::Placed.publish(order_id: 1, customer: customer)
```

See [Ambient Context](/operation/context#events) for the full story.

## What happens on publish

1. Check [suppression](./tracing#suppression) – skip everything if suppressed
2. Serialize the current trace (used for persistence and dispatch)
3. Persist to `event_store` if configured (failure doesn't halt)
4. Fire the `:event_published` [instrumentation](/tooling/instrumentation) notification
5. Find subscribed handlers; enqueue every `async` handler first, then run `inline` handlers in the publisher's call stack – so a crashing inline handler can't drop downstream async subscribers. Inside an open database transaction, the async enqueues [wait for the commit](./handling#execution-mode) and are dropped on rollback
