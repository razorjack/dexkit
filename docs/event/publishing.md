---
description: "Dex::Event.publish returns the event. Use it to link later events to their cause or inspect the metadata captured at publication."
---

# Publishing Events

## Publishing from a class

Pass the event's props to `publish`.

```ruby
Order::Placed.publish(order_id: 1, total: BigDecimal("99.99"))
```

## Instance-level publish

If you already have an event instance, call `publish` on it.

```ruby
event = Order::Placed.new(order_id: 1, total: BigDecimal("99.99"))
event.publish
```

Both forms return the event. Each [handler](./handling#execution-mode) chooses when to run.

## Caused by

Pass the earlier event as `caused_by:` to record which change led to this one.

```ruby
order_event = Order::Placed.new(order_id: 1, total: BigDecimal("99.99"))
Shipment::Reserved.publish(order_id: 1, caused_by: order_event)
```

The child event's `caused_by_id` is set to the parent's `id`, and they share the same `trace_id`. When an event is published inside a handler, Dex sets the cause automatically from the handler's event. See [Tracing](./tracing) for details.

## Context

Dex resolves context mappings when it builds the event. For a prebuilt event, that happens at `new`. Later changes to the caller's context leave those prop values unchanged.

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

See [context in events](/operation/context#events) for how Dex resolves these values.

## What happens on publish

1. Dex skips [suppressed events](./tracing#suppression).
2. It serializes the trace and attempts to save the event if you configured `event_store`. A storage failure doesn't stop dispatch.
3. Dex emits the [`:event_published` notification](/tooling/instrumentation).
4. Dex schedules async handlers before calling inline handlers. With Active Record on Rails 7.2+, [enqueue waits for the outermost commit](./handling#execution-mode). A rollback cancels deferred jobs.
