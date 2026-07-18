---
description: "dexkit ships generic primitives – Dex::Kiosk, Dex::Wire, Dex::Wire::Strict, Dex::Input, Dex::Instrumentation, Query.from_serialized, call_serialized, Frame::External – for integrating with systems beyond your Ruby process."
---

# Integration Primitives

dexkit ships generic primitives for integrating with systems beyond your Ruby process – AI agents, message queues, observability pipelines, event replay, and JSON dispatch.

Each primitive is independently useful. Pick the one that solves your problem. They compose freely when you need more.

## The primitives

| Primitive | What it does | Where to look |
|---|---|---|
| [Dex::Kiosk](/tooling/kiosk) | The exposure primitive – a declared, validated, actor-aware set of operations and queries with one return contract | AI agents, MCP servers, public APIs, CLIs |
| [Dex::Wire](/tooling/wire-format) | Canonical Ok/Err/failed/denied codec – turn an outcome into a JSON-safe hash and back | Audit trails, async job results, cross-process replies |
| [Dex::Wire::Strict](/tooling/wire-strict) | Strict JSON projection – refuses anything that isn't already primitive data | Output boundaries where coercion would hide a leak |
| [Dex::Input](/tooling/input) | Strict input preparation – key normalization, unknown-key rejection, value-blind typed failures | Hand-rolled external endpoints, custom dispatch layers |
| [Dex::Instrumentation](/tooling/instrumentation) | Lightweight pub/sub for operation, event, handler, denial, and kiosk dispatch activity | Custom logs, metrics, OpenTelemetry bridges, debug overlays |
| [Query.from_serialized](/query/from-serialized) | Strict sibling of `from_params` – build a query from a serialized hash, nothing silently dropped | Agent-facing and API-facing query execution |
| [Dex::Event.reconstruct](/event/custom-dispatch) | Rebuild a frozen event from serialized payload + metadata | Custom queue consumers, event replay, snapshot restore |
| [Dex::Event.dispatch_received](/event/custom-dispatch) | Run handlers without triggering publish-side hooks | Custom consumers that ingest events from elsewhere |
| [.call_serialized / .call_serialized!](/operation/calling-convention#call-serialized) | Execute Operation or Func from a string-keyed hash (safe or strict) | Webhook endpoints, generic admin tooling, replay-from-log |
| [Dex.configuration.service_name](/guide/installation) | Service identity for log context and outcome enrichment | Multi-service log correlation, trace metadata |
| [Frame::External](/operation/tracing#external-frames) | Generic trace frame for opaque external invocations | Webhooks, scheduled batches, third-party API calls |

`Dex::Kiosk` sits with `Dex::Wire` and `Dex::Instrumentation` as the third pillar of the integration story – and it's the composition of the strict primitives: `Dex::Input` prepares the input, `Query.from_serialized` builds queries, and `Dex::Wire::Strict` protects the output. Use the assembled boundary, or use the parts to build your own.

## Example: forward events to a message queue

```ruby
# Subscribe once at boot.
Dex::Instrumentation.subscribe(:event_published) do |_name, payload|
  event = payload[:event]
  next unless event.class.respond_to?(:_topic)
  next if event.metadata.origin_service  # don't echo received events

  MyQueueAdapter.publish(
    topic: event.class._topic,
    payload: event.as_json,
    origin: Dex.configuration.service_name
  )
end
```

Each service decides which events get a `_topic` class method. The instrumentation hook fires after local persistence and before handlers run, so a queue outage never blocks the publisher.

## Example: consume events from a message queue

```ruby
MyQueueAdapter.subscribe(topics: Dex::Event.registry.filter_map { it._topic }) do |msg|
  event_class = _topic_registry[msg.topic]
  event = Dex::Event.reconstruct(event_class, msg.payload, msg.metadata)
  Dex::Event.dispatch_received(event, origin: msg.origin)
end
```

`dispatch_received` runs handlers locally without re-emitting `:event_published`, so the message won't echo back onto the queue. The incoming event's `metadata.origin_service` tells handlers where it came from.

## Example: replay an operation outcome from an audit row

```ruby
row = AuditLog.find_by!(execution_id: "op_...")
outcome = Dex::Wire.decode(row.outcome_hash)

case outcome
in Dex::Ok[value]  then puts "Returned: #{value}"
in Dex::Err[error] then puts "Failed: #{error.code} – #{error.message}"
end
```

`Wire.decode` handles Ok/Err symmetrically and raises `FailedOutcome` for rows that captured an uncaught exception.

## Example: bridge instrumentation to OpenTelemetry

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

`:operation_finished` fires after the run completes, so the span is emitted as a retroactive record of the finished execution. Adjust the API to whatever your OTEL/APM library expects – the point is a finished span, not an open one. The subscriber is invoked synchronously in registration order; keep the work light and let the library handle buffering.

## Going further

Combining `call_serialized`, `Wire`, `Frame::External`, and `Instrumentation` lets you build JSON-based cross-process operation dispatch over any transport you prefer – HTTP, gRPC, SQS, Kafka, custom. dexkit ships the pieces; you assemble the integration that fits your infrastructure.
