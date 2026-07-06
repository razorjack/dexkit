---
description: "Dex::Instrumentation – lightweight pub/sub notifications for operation, event, and handler activity. Zero cost when no one subscribes."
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

`outcome:` is a `Dex::Ok`, `Dex::Err`, or – when an uncaught exception propagated – the raw `Exception` object. Pattern-match to branch:

```ruby
Dex::Instrumentation.subscribe(:operation_finished) do |_name, payload|
  case payload[:outcome]
  in Dex::Ok[value]  then log.info("ok", value: value)
  in Dex::Err[error] then log.warn("err", code: error.code)
  in Exception => e  then log.error("crash", class: e.class.name, message: e.message)
  end
end
```

`duration_ms` is computed with `Process::CLOCK_MONOTONIC` and rounded to 3 decimals.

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
handle = Dex::Instrumentation.subscribe(:operation_finished) { |_, _| ... }

# Remove a specific subscriber.
Dex::Instrumentation.unsubscribe(handle)

# Nuclear: remove every subscriber.
Dex::Instrumentation.clear!
```

`subscribe` and `subscribe_all` return the block they registered, so you can unsubscribe surgically. `clear!` is the hammer for test cleanup.

## A metrics example

```ruby
Dex::Instrumentation.subscribe(:operation_finished) do |_name, payload|
  StatsD.timing("dex.operation.duration", payload[:duration_ms],
    tags: ["class:#{payload[:class].name}",
           "outcome:#{payload[:outcome].class.name.split('::').last.downcase}"])
end
```

Tags by class and outcome. One line at subscribe time; every operation run gets a timing metric.
