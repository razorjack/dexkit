---
description: "Dex::Instrumentation – lightweight pub/sub notifications for operation, event, handler, webhook, denial, and kiosk activity. Zero cost when no one subscribes."
---

# Instrumentation

`Dex::Instrumentation` is a lightweight notification bus for observing dexkit activity. Subscribe to operation lifecycle, event publishing, and handler runs to power custom logging, metrics, or APM bridges.

No subscribers, no cost. A `notify` with nothing listening is a fast no-op.

## Subscribing

```ruby
Dex::Instrumentation.subscribe(:operation_finished) do |name, payload|
  # payload: { class:, execution_id:, trace_id:, outcome:, duration_ms:, params: }
end

Dex::Instrumentation.subscribe(:event_published, :event_received) do |name, payload|
  # same block fires for both events
end

Dex::Instrumentation.subscribe_all do |name, payload|
  # fires for every notification
end
```

Subscribers run synchronously in registration order. A raising subscriber crashes the triggering operation – that's deliberate, so misbehaving observers are loud, not silent. Wrap in `rescue` inside your block if you prefer graceful degradation.

## Notification points

| Event | When it fires | Payload |
|---|---|---|
| `:operation_started` | Before an operation or func runs | `class:`, `execution_id:`, `trace_id:`, `params:` |
| `:operation_finished` | After an operation or func returns | `class:`, `execution_id:`, `trace_id:`, `outcome:`, `duration_ms:`, `params:` |
| `:operation_enqueued` | After an operation is enqueued via `async` | `class:`, `execution_id:` (the ticket's id, or `nil` for fire-and-forget), `queue:`, `scheduled_in:`, `scheduled_at:`, `ticketed:`, `trace_id:` |
| `:event_published` | After local persistence, before handlers run | `event:`, `trace_id:` |
| `:event_received` | When an event arrives via `Dex::Event.dispatch_received` | `event:`, `origin:`, `trace_id:` |
| `:handler_started` | Before an event handler runs | `class:`, `execution_id:`, `event_class:`, `event_id:` |
| `:handler_finished` | After an event handler returns | `class:`, `execution_id:`, `event_class:`, `event_id:`, `outcome:`, `duration_ms:` |
| `:handler_retrying` | When an async handler attempt fails and a retry is scheduled | `class:`, `event_class:`, `event_id:`, `attempt_number:`, `delay:`, `error:` |
| `:operation_denied` | When [authorization](/operation/authorization) denies an operation | `class:`, `phase:` (`:enqueue` or `:execute`), `execution_id:`, `trace_id:`, `action:`, `actor:` |
| `:kiosk_dispatch_started` | Before a [Dex::Kiosk](/tooling/kiosk) dispatch runs | `dispatch_id:`, `kiosk:`, `item:`, `source:`, `trace_id:`, `actor:` |
| `:kiosk_dispatch_finished` | After a kiosk dispatch returns its outcome | `dispatch_id:`, `kiosk:`, `item:`, `source:`, `outcome:`, `code:`, `duration:`, `trace_id:`, `actor:` |
| `:kiosk_dispatch_failed` | When something breaks inside a kiosk dispatch (before it's scrubbed to `:dispatch_failed`) | `dispatch_id:`, `kiosk:`, `item:`, `error_class:`, `path:`, `trace_id:`, `actor:` |
| `:webhook_received` | When a [webhook](/webhook/) delivery enters, before verification | `source:`, `class:`, `execution_id:`, `trace_id:` |
| `:webhook_finished` | On every inline outcome and every async worker run | `status:`, `code:`, `duration_ms:`, `source:`, `route:`, `class:`, `execution_id:`, `delivery_id:`, `trace_id:`, `actor:` (worker runs also carry `attempt:`) |
| `:webhook_failed` | Whenever a delivery fails terminally | `exception:` (nil for a declared `fail!` with no exception) plus the `:webhook_finished` payload |
| `:webhook_retrying` | When an async webhook attempt fails and a retry is scheduled | `class:`, `delivery_key:`, `attempt_number:`, `delay:`, `code:`, `error:` |
| `:webhook_fenced` | When a stale claim owner's transition is dropped after a lease takeover | `key:`, `webhook_class:`, `intended_status:` |
| `:webhook_recovered` | Once per `Dex::Webhook.recover` | `reenqueued:`, `rerun:`, `abandoned:`, `skipped:` |
| `:webhook_pruned` | Once per `Dex::Webhook.prune` | `completed:`, `abandoned:` |

On operation and handler events, `outcome:` is a `Dex::Ok`, `Dex::Err`, or – when an uncaught exception propagated – the raw `Exception` object. Pattern-match to branch:

```ruby
Dex::Instrumentation.subscribe(:operation_finished) do |_name, payload|
  case payload[:outcome]
  in Dex::Ok[value] then log.info("ok", value: value)
  in Dex::Err[error] then log.warn("err", code: error.code)
  in Exception => e then log.error("crash", class: e.class.name, message: e.message)
  end
end
```

`duration_ms` is computed with `Process::CLOCK_MONOTONIC` and rounded to 3 decimals.

## Denial and kiosk events

`:operation_denied` fires when the [authorization checkpoint](/operation/authorization) denies an operation – `phase:` tells you whether it happened at `.async` enqueue time or at execution. Workers reporting a scoped-ref miss emit the same event with an additional `target:` (`{ class: }`).

The `:kiosk_dispatch_*` events cover every `Dex::Kiosk.call` – started and finished bracket each dispatch, and failed fires whenever an internal error was scrubbed into a `:dispatch_failed` outcome (the payload carries `error_class:` and, for input errors, the offending `path:` – this is the only place the real failure surfaces, so subscribe to it in production). On `:kiosk_dispatch_finished`, `outcome:` is a classification Symbol – `:ok`, `:unknown`, `:invalid`, `:denied`, `:failed`, or `:error` – `code:` is the `Err` code (or `nil` for `Ok`), and `duration:` is a Float in seconds.

```ruby
Dex::Instrumentation.subscribe(:kiosk_dispatch_finished) do |_name, payload|
  StatsD.increment("kiosk.dispatch",
    tags: ["item:#{payload[:item]}", "outcome:#{payload[:outcome]}"])
end
```

These payloads sit in a stricter safety tier than the rest of the bus: `actor:` is always the reduced identity – `{ type:, id: }` – never the live principal or its full descriptor. No raw params, no serializer output, no error messages, no record data. They are safe to forward to logs and metrics pipelines as-is.

## Webhook events

The `:webhook_*` events bracket every delivery through a [`Dex::Webhook`](/webhook/) endpoint – received before verification, finished on every inline outcome and every async worker run (with `status:` and the `discard!`/`fail!` `code:`; worker runs add `attempt:`), and failed firing whenever a delivery fails terminally, for error-tracker subscribers. `:webhook_failed` carries `exception: nil` when the terminal failure is a declared `fail!` code with no underlying exception – subscribers must handle that. `:webhook_retrying` is the failure signal for retried async attempts (each retry looks like a fresh successful job to the queue backend), `:webhook_fenced` reports a stalled worker's dropped transition after a lease takeover, and `:webhook_recovered` / `:webhook_pruned` fire once per `Dex::Webhook.recover` / `.prune` so a cron sweep that abandons deliveries is not invisible.

Webhook payloads live in the same safety tier as the kiosk events, with an extra rule for the boundary: **never the body, headers, payload, or props** – value-blind end to end, and `actor:` is the reduced `{ type:, id: }`. See [Receiving](/webhook/receiving#instrumentation) for the delivery lifecycle these events narrate.

## Emitting your own notifications

```ruby
Dex::Instrumentation.notify(:cache_hit, key: "user:42", source: "redis")
```

Any event name works. Subscribers use the same API whether listening to dexkit's built-in notifications or your own.

When building a notification payload is itself expensive, guard it with `interested?`:

```ruby
if Dex::Instrumentation.interested?(:cache_hit, :cache_miss)
  Dex::Instrumentation.notify(:cache_hit, key: key, snapshot: build_snapshot)
end
```

`interested?(*events)` returns true when any subscriber would see one of the given events (including `subscribe_all` subscribers). Dexkit uses it internally so operation calls skip payload construction entirely when nobody is listening.

## Cleanup

```ruby
handle = Dex::Instrumentation.subscribe(:operation_finished) do |_name, payload|
  Rails.logger.info("operation finished: #{payload[:execution_id]}")
end

# Remove a specific subscriber.
Dex::Instrumentation.unsubscribe(handle)

# Nuclear: remove every subscriber.
Dex::Instrumentation.clear!
```

`subscribe` and `subscribe_all` return the block they registered, so you can unsubscribe surgically. `clear!` is the hammer for test cleanup.

## A metrics example

```ruby
Dex::Instrumentation.subscribe(:operation_finished) do |_name, payload|
  outcome = payload[:outcome].class.name.split("::").last.downcase
  StatsD.timing("dex.operation.duration", payload[:duration_ms],
    tags: ["class:#{payload[:class].name}", "outcome:#{outcome}"])
end
```

Tags by class and outcome. One line at subscribe time; every operation run gets a timing metric.
