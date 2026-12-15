---
description: "Dex::Event.reconstruct rebuilds an event from stored data. Dispatch it to subscribers without publishing it again."
---

# Custom Dispatch

When a consumer reads an event from a queue or log, rebuild the event from its saved props and metadata. Dispatch it only when you want subscribers to run.

## Reconstruct

```ruby
event = Dex::Event.reconstruct(Order::Placed, payload_hash, metadata_hash)
# or by class name string
event = Dex::Event.reconstruct("Order::Placed", payload_hash, metadata_hash)
```

- `payload_hash` – string- or symbol-keyed hash of prop values
- `metadata_hash` – string- or symbol-keyed hash with `id`, `timestamp`, `trace_id`, `caused_by_id`, `event_ancestry`

`reconstruct` returns a frozen event. It converts values such as dates, decimals and arrays of references using the same rules as async handlers.

Supply `id`, `timestamp` and `trace_id` in the metadata. `caused_by_id`, `event_ancestry` and `origin_service` are optional. An unknown class or prop, duplicate string and symbol keys, a missing required prop or an invalid value raises `ArgumentError`.

## Dispatch received

```ruby
event = Dex::Event.reconstruct(Order::Placed, payload, metadata)
Dex::Event.dispatch_received(event, origin: "orders")
```

`dispatch_received` sends a copy of the event to its subscribers. Each handler uses its [configured mode](./handling#execution-mode). Dex emits `:event_received` with the event and origin. It skips storage and `:event_published`, so a subscriber that forwards published events to a queue won't send the received event back.

The method returns the copy with `origin_service` set, or `nil` if [suppression](./tracing#suppression) prevented dispatch.

## Origin metadata

```ruby
event.metadata.origin_service  # => "orders" (nil for locally-published events)
```

## A custom consumer

```ruby
def receive(payload:, origin:)
  allowed = { "Order::Placed" => Order::Placed }
  type = allowed.fetch(payload.fetch("type"))
  event = Dex::Event.reconstruct(type, payload["payload"], payload["metadata"])
  Dex::Event.dispatch_received(event, origin: origin)
end
```

## Replay from a log

```ruby
EventLog.where(replayed: false).find_each do |row|
  event = Dex::Event.reconstruct(row.event_class, row.payload, row.metadata)
  Dex::Event.dispatch_received(event, origin: row.service)
  row.update!(replayed: true)
end
```

Replay invokes the handlers again. Check that they can process a repeated delivery before replaying a log. [Suppression](./tracing#suppression) applies to event classes.
