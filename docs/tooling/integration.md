---
description: "Dex integration APIs connect Rails to message queues and monitoring systems. Forward events, replay stored results and trace external calls."
---

# Integration Primitives

Choose the API that fits the data you're exchanging. A queue consumer needs an event and its metadata. A caller waiting for the result of an operation needs the value, a business error or a failure it can handle.

## Integration APIs

| Primitive | What it does | Where to look |
|---|---|---|
| [Dex::Kiosk](/tooling/kiosk) | List and run selected operations and queries for a principal | AI tools, APIs and CLIs |
| [Dex::Wire](/tooling/wire-format) | Encode and decode results, exceptions and denials | Stored outcomes and replies |
| [Dex::Wire::Strict](/tooling/wire-strict) | Reject unsupported JSON values | Custom serializers |
| [Dex::Input](/tooling/input) | Check keys and values and report invalid paths | Controllers and queue consumers |
| [Dex::Instrumentation](/tooling/instrumentation) | Lightweight pub/sub for operation, event, handler, denial, and kiosk dispatch activity | Custom logs, metrics, OpenTelemetry bridges, debug overlays |
| [Query.from_serialized](/query/from-serialized) | Reject invalid filters before running a query | API searches and exports |
| [Dex::Event.reconstruct](/event/custom-dispatch) | Rebuild a frozen event from serialized payload + metadata | Custom queue consumers, event replay, snapshot restore |
| [Dex::Event.dispatch_received](/event/custom-dispatch) | Run handlers without triggering publish-side hooks | Custom consumers that ingest events from elsewhere |
| [call_serialized and call_serialized!](/operation/calling-convention#call_serialized) | Convert a hash to operation or function arguments | Stored requests and messages |
| [Dex.configuration.service_name](/guide/installation) | Service identity for log context and outcome enrichment | Multi-service log correlation, trace metadata |
| [Frame::External](/operation/tracing#external-frames) | Record a call in the current trace | Webhooks, scheduled batches and external services |

A kiosk uses `Dex::Input` for arguments, `Query.from_serialized` for searches and `Dex::Wire::Strict` for results. Use the individual methods when implementing your own interface.

## Forwarding events to a queue

```ruby
# Subscribe once at boot.
Dex::Instrumentation.subscribe(:event_published) do |_name, payload|
  event = payload[:event]
  next unless event.class.respond_to?(:topic)
  next if event.metadata.origin_service  # don't echo received events

  MyQueueAdapter.publish(
    topic: event.class.topic,
    payload: event.props_to_h,
    metadata: event.metadata.as_json,
    origin: Dex.configuration.service_name
  )
end
```

This example uses a `topic` method on the event classes you want to forward. The subscriber runs synchronously after the local storage attempt and before handlers run. A slow queue delays publication. If `publish` raises, the exception can interrupt dispatch. When delivery must survive a queue outage, consider storing the outgoing message in the same transaction as the change and forwarding it from a worker.

## Reading events from a queue

```ruby
topics = { "orders.placed" => Order::Placed }
MyQueueAdapter.subscribe(topics: topics.keys) do |msg|
  event_class = topics.fetch(msg.topic)
  event = Dex::Event.reconstruct(event_class, msg.payload, msg.metadata)
  Dex::Event.dispatch_received(event, origin: msg.origin)
end
```

Map each topic to an allowed class. `dispatch_received` runs local subscribers and emits `:event_received`, so the forwarding subscriber above won't publish the message again. Handlers can read `metadata.origin_service`.

## Reading a saved operation result

```ruby
row = AuditLog.find_by!(execution_id: "op_...")
include Dex::Match

outcome = Dex::Wire.decode(row.outcome_hash)

case outcome
in Ok[value]  then puts "Returned: #{value}"
in Err[error] then puts "Failed: #{error.code} – #{error.message}"
end
```

`Wire.decode` returns `Ok` or `Err` for business outcomes. A stored exception raises `Dex::Wire::FailedOutcome` and a denial raises `Dex::NotAuthorized`.

## Reporting timings to OpenTelemetry

```ruby
Dex::Instrumentation.subscribe(:operation_finished) do |_name, payload|
  duration_ns = (payload[:duration_ms] * 1_000_000).to_i
  start_time = Time.now - payload[:duration_ms] / 1000.0

  span = tracer.start_span(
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

`:operation_finished` runs after the operation returns or raises. Use the reported duration to describe the completed span. Keep the subscriber short because it runs in the caller's thread.
