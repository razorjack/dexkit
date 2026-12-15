---
description: "Dex::Event records which event caused a publication. Follow a chain of events or suppress selected classes while a block runs."
---

# Tracing & Suppression

## Causality tracing

Each event has its own `ev_` ID. Related events share a `trace_id`. Use `caused_by:` to identify the immediate parent.

### Using caused_by

```ruby
order_placed = Order::Placed.new(order_id: 1, total: BigDecimal("99.99"))

Shipment::Reserved.publish(order_id: 1, caused_by: order_placed)
# caused_by_id = order_placed.id
# event_ancestry = [order_placed.id]
```

### Handler context (automatic)

When a handler publishes an event, Dex uses the event being handled as the cause by default.

```ruby
class OnOrderPlaced < Dex::Event::Handler
  on Order::Placed

  def perform
    Shipment::Reserved.publish(order_id: event.order_id)
    # caused_by_id = event.id (automatic)
    # event_ancestry = event.event_ancestry + [event.id]
  end
end
```

### Event ancestry

`event_ancestry` lists ancestor event IDs in order. You can read the chain without loading each parent separately.

```ruby
e1 = Order::Placed.new(order_id: 1, total: BigDecimal("99.99"))
e2 = Shipment::Reserved.publish(order_id: 1, caused_by: e1)
e3 = Shipment::Shipped.publish(order_id: 1, caused_by: e2)

e1.event_ancestry  # => []
e2.event_ancestry  # => ["ev_...e1"]
e3.event_ancestry  # => ["ev_...e1", "ev_...e2"]

# Build a materialized path for audit trails
path = (e3.event_ancestry + [e3.id]).join("|")
```

### Metadata

Inspect these fields on the event.

| Field | Description |
|---|---|
| `id` | Stripe-style `ev_` prefixed ID (23 chars) |
| `timestamp` | UTC time of creation |
| `trace_id` | Shared correlation ID (`tr_` prefixed or external) |
| `caused_by_id` | Parent event's `id` (nil for root events) |
| `event_ancestry` | Array of ancestor event IDs (empty for root events) |
| `origin_service` | Originating service name, set by [`dispatch_received`](./custom-dispatch#origin-metadata) (nil for locally-published events) |

See [Operation tracing](/operation/tracing) for traces that include handlers and operations.

## Suppression

During a migration, use `suppress` to skip publications that would otherwise trigger notifications. You can nest suppression blocks.

```ruby
# Suppress all events
Dex::Event.suppress do
  Order::Placed.publish(order_id: 1, total: BigDecimal("99.99"))  # skipped
end

# Suppress specific classes
Dex::Event.suppress(Order::Placed) do
  Order::Placed.publish(order_id: 1, total: BigDecimal("99.99"))  # skipped
  Employee::Onboarded.publish(employee_id: 1)        # published normally
end

# Suppress multiple classes
Dex::Event.suppress(Order::Placed, Employee::Onboarded) do
  # both suppressed
end
```

Suppressing a parent event class also suppresses its subclasses.

```ruby
class Order::PriorityPlaced < Order::Placed; end

Dex::Event.suppress(Order::Placed) do
  Order::PriorityPlaced.publish(order_id: 1, total: BigDecimal("49.99"))  # also suppressed
end
```
