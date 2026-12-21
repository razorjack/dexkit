---
description: "Dex::Instrumentation notifies subscribers about operations, handlers, kiosk calls and webhook deliveries. Record timings and failures."
---

# Instrumentation

Subscribe to `Dex::Instrumentation` to collect timings, count outcomes or report failures. A subscriber receives the event name and a payload hash.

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

Subscribers run synchronously in registration order. A slow subscriber delays the caller, and an exception can interrupt the work that triggered it. Handle reporting errors inside your subscriber if the caller should continue.

## Notification points

| Event | When it fires | Payload |
|---|---|---|
| `:operation_started` | Before an operation or func runs | `class:`, `execution_id:`, `trace_id:`, `params:` |
| `:operation_finished` | After an operation or func returns | `class:`, `execution_id:`, `trace_id:`, `outcome:`, `duration_ms:`, `params:` |
| `:operation_enqueued` | After an operation is enqueued via `async` | `class:`, `execution_id:` (the ticket's id, or `nil` for fire-and-forget), `queue:`, `scheduled_in:`, `scheduled_at:`, `ticketed:`, `trace_id:` |
| `:operation_retrying` | When an async operation run fails and its [`retries`](/operation/async#retries) schedule another attempt | `class:`, `execution_id:` (the ticket's id, or `nil` for fire-and-forget), `attempt_number:`, `delay:`, `error:` |
| `:event_published` | After local persistence, before handlers run | `event:`, `trace_id:` |
| `:event_received` | When an event arrives via `Dex::Event.dispatch_received` | `event:`, `origin:`, `trace_id:` |
| `:handler_started` | Before an event handler runs | `class:`, `execution_id:`, `event_class:`, `event_id:` |
| `:handler_finished` | After an event handler returns | `class:`, `execution_id:`, `event_class:`, `event_id:`, `outcome:`, `duration_ms:` |
| `:handler_retrying` | When an async handler attempt fails and a retry is scheduled | `class:`, `event_class:`, `event_id:`, `attempt_number:`, `delay:`, `error:` |
| `:operation_denied` | When [authorization](/operation/authorization) denies an operation | `class:`, `phase:` (`:enqueue` or `:execute`), `execution_id:`, `trace_id:`, `action:`, `actor:` |
| `:kiosk_dispatch_started` | Before a [Dex::Kiosk](/tooling/kiosk) dispatch runs | `dispatch_id:`, `kiosk:`, `item:`, `source:`, `trace_id:`, `actor:` |
| `:kiosk_dispatch_finished` | After a kiosk dispatch returns its outcome | `dispatch_id:`, `kiosk:`, `item:`, `source:`, `outcome:`, `code:`, `duration:`, `trace_id:`, `actor:` |
| `:kiosk_dispatch_failed` | When kiosk dispatch reports an internal failure | `dispatch_id:`, `kiosk:`, `item:`, `error_class:`, `path:`, `trace_id:`, `actor:` |
| `:webhook_received` | When a [webhook](/webhook/) delivery enters, before verification | `source:`, `class:`, `execution_id:`, `trace_id:` |
| `:webhook_finished` | On every inline outcome and every async worker run | `status:`, `code:`, `duration_ms:`, `source:`, `route:`, `class:`, `execution_id:`, `delivery_id:`, `trace_id:`, `actor:` (worker runs also carry `attempt:`) |
| `:webhook_failed` | Whenever a delivery fails terminally | `exception:` (nil for a declared `fail!` with no exception) plus the `:webhook_finished` payload |
| `:webhook_retrying` | When an async webhook attempt fails and a retry is scheduled | `class:`, `delivery_key:`, `attempt_number:`, `delay:`, `code:`, `error:` |
| `:webhook_fenced` | When a stale claim owner's transition is dropped after a lease takeover | `key:`, `webhook_class:`, `intended_status:` |
| `:webhook_recovered` | Once per `Dex::Webhook.recover` | `reenqueued:`, `rerun:`, `abandoned:`, `skipped:` |
| `:webhook_pruned` | Once per `Dex::Webhook.prune` | `completed:`, `abandoned:` |

For operations and handlers, `outcome` contains `Ok`, `Err` or the uncaught exception. Include `Dex::Match` to use the short names.

```ruby
Dex::Instrumentation.subscribe(:operation_finished) do |_name, payload|
  case payload[:outcome]
  in Ok then log.info("completed")
  in Err[error] then log.warn("rejected", code: error.code)
  in Exception => e then log.error("failed", class: e.class.name)
  end
end
```

`duration_ms` is computed with `Process::CLOCK_MONOTONIC` and rounded to 3 decimals.

## Denial and kiosk events

`:operation_denied` includes the phase of the [permission check](/operation/authorization), such as enqueue or execution. When a worker cannot resolve a scoped reference, the notification includes the target class.

Each kiosk call emits start and finish notifications. Subscribe to `:kiosk_dispatch_failed` for the underlying error class and, for input errors, the path. On `:kiosk_dispatch_finished`, `outcome` is `:ok`, `:unknown`, `:invalid`, `:denied`, `:failed` or `:error`. `code` is the error code or `nil` for success. `duration` is in seconds.

```ruby
Dex::Instrumentation.subscribe(:kiosk_dispatch_finished) do |_name, payload|
  StatsD.increment("kiosk.dispatch",
    tags: ["item:#{payload[:item]}", "outcome:#{payload[:outcome]}"])
end
```

These notifications use the actor's type and ID. They omit the principal, full descriptor, raw arguments and serializer output.

## Webhook events

`:webhook_received` runs before verification. `:webhook_finished` reports the status and code for inline outcomes and worker runs. Worker runs include `attempt`. A terminal failure emits `:webhook_failed`. Its exception can be `nil` for a declared `fail!`.

Use `:webhook_retrying` to count retries that the queue sees as separate jobs. `:webhook_fenced` means a worker lost its lease before updating the delivery. Each recovery or pruning run reports totals through `:webhook_recovered` or `:webhook_pruned`.

[Webhook notifications](/webhook/receiving#instrumentation) omit the request body, headers, payload and props. The actor includes only type and ID. Exception messages may still contain private data.

## Emitting your own notifications

```ruby
Dex::Instrumentation.notify(:cache_hit, key: "user:42", source: "redis")
```

You can subscribe to application events in the same way.

Check `interested?` before building a costly payload.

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
