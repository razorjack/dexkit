# Dex Integration Primitives – LLM Reference

Compact reference for AI coding agents. Full docs: https://dex.razorjack.net/tooling/integration · Source: https://github.com/razorjack/dexkit

Install with `rake dex:guides` or copy manually where useful.

These primitives are generic building blocks for integrations – observability, event replay, JSON dispatch, outcome serialization, custom queue consumers. Each is independently useful. None is tied to a specific transport or infrastructure.

---

## Dex::Wire – canonical outcome codec

Encodes and decodes operation outcomes (Ok / Err / uncaught-exception) as JSON-safe hashes.

```ruby
# Execute + encode in one step.
hash = Dex::Wire.execute(operation: "Order::Place", service: "orders") do
  Order::Place.call(customer: 42, product: 7, quantity: 2)
end
# => { status: "ok", value: "ord_123" }
# => { status: "error", code: "out_of_stock", message: "...", details: {...} }
# => { status: "failed", service: "orders", operation: "Order::Place",
#      exception_class: "RuntimeError", exception_message: "...", trace_id: "tr_..." }

# Direct encode of a known Ok/Err.
Dex::Wire.encode(result)

# Sentinel for routing layers – "this key is unknown."
Dex::Wire.not_found(key: "orders.unknown")
# => { status: "not_found", key: "orders.unknown" }

# Decode.
Dex::Wire.decode(hash)                             # Dex::Ok | Dex::Err
Dex::Wire.decode(status: "failed", ...)            # raises Dex::Wire::FailedOutcome
Dex::Wire.decode(status: "not_found", key: "x")    # raises Dex::Wire::NotFound
Dex::Wire.decode(status: "weird", ...)             # raises Dex::Wire::MalformedResponse
```

`FailedOutcome` carries `service`, `operation`, `exception_class`, `exception_message`, `trace_id`. `NotFound` carries `key`. Both string and symbol keys decode. `service` and `operation` are nil-safe.

Use for: audit log outcomes, async job result storage, cross-process replies, replay-from-storage.

---

## Dex::Instrumentation – pub/sub notifications

Subscribe to dexkit activity. Zero cost when no subscribers.

```ruby
Dex::Instrumentation.subscribe(:operation_finished) do |name, payload|
  # payload: { class:, execution_id:, outcome:, duration_ms: }
end

Dex::Instrumentation.subscribe(:event_published, :event_received) do |name, payload|
  # same block fires for both
end

Dex::Instrumentation.subscribe_all { |name, payload| ... }

Dex::Instrumentation.notify(:custom_event, key: "value")
Dex::Instrumentation.clear!   # tests
```

Built-in notification events:

| Event | Payload |
|---|---|
| `:operation_started` | `class:`, `execution_id:`, `trace_id:`, `params:` |
| `:operation_finished` | `class:`, `execution_id:`, `trace_id:`, `outcome:`, `duration_ms:`, `params:` |
| `:event_published` | `event:`, `trace_id:` |
| `:event_received` | `event:`, `origin:`, `trace_id:` |
| `:handler_started` | `class:`, `execution_id:`, `event_class:`, `event_id:` |
| `:handler_finished` | `class:`, `execution_id:`, `event_class:`, `event_id:`, `outcome:`, `duration_ms:` |
| `:handler_retrying` | `class:`, `event_class:`, `event_id:`, `attempt_number:`, `delay:`, `error:` |

`outcome:` is a `Dex::Ok`, `Dex::Err`, or raw `Exception`. Pattern-match to branch. `duration_ms` uses `CLOCK_MONOTONIC`.

Subscribers run synchronously in registration order. A raising subscriber crashes the triggering operation – deliberate, so observers are loud, not silent.

Use for: custom logging, metrics, OpenTelemetry bridges, forwarding events to queues, `:event_published` → external systems.

---

## Dex::Event.reconstruct / Dex::Event.dispatch_received

```ruby
# Rebuild a frozen event instance from a serialized payload + metadata.
event = Dex::Event.reconstruct(Order::Placed, payload, metadata)
event = Dex::Event.reconstruct("Order::Placed", payload, metadata)  # by name

# Run handlers WITHOUT publish-side effects (no persistence,
# no :event_published). Use for events received from elsewhere.
Dex::Event.dispatch_received(event, origin: "orders")
```

`reconstruct` accepts:
- `payload`: String- or symbol-keyed hash of prop values (same shape as `event._props_as_json`).
- `metadata`: String- or symbol-keyed hash with `id`, `timestamp`, `trace_id`, `caused_by_id`, `event_ancestry`.

Missing class name → `ArgumentError`. Missing timestamp → `ArgumentError`. Complex types (nested arrays, `BigDecimal`, `Date`, `_Ref`) round-trip via the standard coercion path.

`dispatch_received`:
- Honors `Dex::Event.suppress`.
- Emits `:event_received` (never `:event_published`).
- Stamps `event.metadata.origin_service` with `origin:` on the dispatched clone; input event unchanged.
- Runs handlers in their declared `mode :inline` / `mode :async`.

Use for: custom message-queue consumers, event replay tooling, snapshot restoration, "ingest-from-log" rebuilds.

---

## call_serialized on Operation and Func

Execute from a string- or symbol-keyed hash. Coerces declared props' values; skips keys that weren't provided, so ambient context and prop defaults still apply.

```ruby
Order::Place.call_serialized({ "customer" => 42, "product" => 7, "quantity" => 2 })
# => Ok / Err

Shipping::Estimate.call_serialized(cart: cart_hash, destination: "DE")
# Same coercion rules; ambient Dex::Trace / Dex.context still active.
```

Returns Ok/Err, same as `.call`. Invalid params raise `Literal::TypeError`, same as passing bad kwargs.

Use for: webhook endpoints, queue consumers, generic admin tooling, replay-from-log.

---

## Dex.configuration.service_name

```ruby
Dex.configure do |c|
  c.service_name = "orders"
end

Dex.configuration.service_name  # => "orders" (nil by default)
```

Validation: must be a non-empty `String`, or `nil` to reset. Other values raise `ArgumentError`.

Used by `Dex::Wire.execute` to populate `service:` in failed outcomes. Available generally for log context and multi-service trace correlation.

---

## Dex::Trace::Frame::External

Generic trace frame for "we crossed an opaque boundary" – webhooks, scheduled batches, third-party APIs.

```ruby
frame = Dex::Trace::Frame::External.new(
  id: Dex::Id.generate("ext_"),
  kind: "webhook",        # user-assigned string
  target: "stripe.charge", # user-assigned string
  duration_ms: nil          # populate after the wrapped call returns
)

Dex::Trace.with_frame(frame) do
  StripeApi.create_charge(amount: 1000)
end

Dex::Trace.to_s
# => "user:42 > Order::Charge(op_3kPm8N) > stripe.charge [webhook]"
```

Serializes and restores via `Trace.dump` / `Trace.restore`. Dispatches via `Frame.build(type: :external, ...)`. Fields: `id`, `kind`, `target`, `duration_ms`.

`with_frame(frame, trace_id: "tr_...")` – when no trace is active, auto-starts one seeded with the given id (continue a trace id carried by an incoming payload). Ignored when a trace is already running.

Use for: webhook entry points, scheduled job batches, third-party API call instrumentation.

---

## Worked example: forward events to a queue

```ruby
Dex::Instrumentation.subscribe(:event_published) do |_name, payload|
  event = payload[:event]
  next unless event.class.respond_to?(:_topic) && event.class._topic
  next if event.metadata.origin_service

  MyQueueAdapter.publish(
    topic: event.class._topic,
    payload: event.as_json,
    metadata: {
      origin: Dex.configuration.service_name,
      trace_id: event.trace_id
    }
  )
end
```

Dispatches after local persistence, before handlers run. Queue outages don't block the publisher.

## Worked example: consume from a queue

```ruby
MyQueueAdapter.subscribe(topics: topics) do |msg|
  event = Dex::Event.reconstruct(
    msg.event_class_name,
    msg.payload,
    msg.metadata
  )
  Dex::Event.dispatch_received(event, origin: msg.origin)
end
```

`dispatch_received` never emits `:event_published`, so the forward-to-queue subscriber above doesn't echo.

## Worked example: replay outcome from audit row

```ruby
row = AuditLog.find_by!(execution_id: "op_...")
outcome = Dex::Wire.decode(row.outcome_hash)

case outcome
in Dex::Ok[value]  then process(value)
in Dex::Err[error] then queue_retry(error)
end
```

## Worked example: OpenTelemetry bridge

```ruby
Dex::Instrumentation.subscribe(:operation_finished) do |_name, payload|
  start_time = Time.now - payload[:duration_ms] / 1000.0
  span = OTEL.tracer.start_span(
    payload[:class].name,
    attributes: {
      "dex.execution_id" => payload[:execution_id],
      "dex.trace_id" => payload[:trace_id],
      "dex.outcome" => payload[:outcome].class.name.split("::").last.downcase
    },
    start_timestamp: start_time
  )
  span.finish(end_timestamp: start_time + payload[:duration_ms] / 1000.0)
end
```

Emits a retroactive finished span for each completed operation.
