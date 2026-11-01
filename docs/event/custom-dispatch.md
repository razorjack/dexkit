---
description: "Dex::Event.reconstruct and Dex::Event.dispatch_received – rebuild frozen events from serialized payloads and run handlers without publish-side hooks. Custom consumers and event replay."
---

# Custom Dispatch

Two public entry points for consumers that rebuild events from somewhere other than `Event.publish` – custom message-queue consumers, event replay tooling, "ingest-from-log" rebuilds, snapshot restoration.

## Reconstruct

```ruby
event = Dex::Event.reconstruct(Order::Placed, payload_hash, metadata_hash)
# or by class name string
event = Dex::Event.reconstruct("Order::Placed", payload_hash, metadata_hash)
```

- `payload_hash` – string- or symbol-keyed hash of prop values
- `metadata_hash` – string- or symbol-keyed hash with `id`, `timestamp`, `trace_id`, `caused_by_id`, `event_ancestry`

Returns a frozen instance with props and metadata populated, identical in shape to what `Event.new` produces. Complex prop types (nested hashes, arrays of refs, `BigDecimal`, `Date`) round-trip correctly – the same coercion path that powers Event's existing async handler serialization.

Reconstruct validates at the boundary – it's the entry point for wire data. Unknown class names, unknown payload keys, a prop given under both a String and a Symbol key, missing required props, and values that don't match the declared prop types all raise `ArgumentError` with a prescriptive message. Metadata must include `id`, `timestamp`, and `trace_id`; `caused_by_id`, `event_ancestry`, and `origin_service` are optional.

## Dispatch received

```ruby
event = Dex::Event.reconstruct(Order::Placed, payload, metadata)
Dex::Event.dispatch_received(event, origin: "orders")
```

Runs every registered handler for the event class, but:

- does **not** persist to the event store – the caller decides when/whether to persist
- does **not** fire the `:event_published` instrumentation hook – so forward-to-queue subscribers don't echo a received event back out

`:event_received` fires instead, with the event and origin. Handler execution honors each handler's declared `mode :inline` / `mode :async`, just like `Event.publish` does.

Returns the dispatched event – the clone carrying `origin_service` – or `nil` when the event class is suppressed.

Suppression (`Dex::Event.suppress`) still applies – a suppressed class skips dispatch.

## Origin metadata

```ruby
event.metadata.origin_service  # => "orders" (nil for locally-published events)
```

When `dispatch_received` runs, the dispatched event carries `origin:` in its metadata so handlers can tell where the event came from. The input event is not mutated – `dispatch_received` clones the event internally and dispatches the clone.

## A custom consumer

```ruby
# Generic "receive from anywhere" plumbing.
def receive(payload:, origin:)
  type = payload["type"]  # "Order::Placed"
  event = Dex::Event.reconstruct(type, payload["payload"], payload["metadata"])
  Dex::Event.dispatch_received(event, origin: origin)
end
```

Call it from an SQS consumer, a Kafka reader, a webhook endpoint, a WebSocket listener – whatever fits. `Event.reconstruct` and `Event.dispatch_received` are transport-agnostic.

## Replay from a log

```ruby
EventLog.where(replayed: false).find_each do |row|
  event = Dex::Event.reconstruct(row.event_class, row.payload, row.metadata)
  Dex::Event.dispatch_received(event, origin: row.service)
  row.update!(replayed: true)
end
```

Re-runs handlers without re-persisting. Pair with suppression to silence specific handlers during replay.
