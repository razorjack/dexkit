---
description: Dex::Operation async execution — run operations in the background via ActiveJob with queue selection, scheduling, and trace propagation.
---

# Async

Run operations in the background via ActiveJob. Properties are serialized to JSON, enqueued, and deserialized when the job executes.

## Basic usage

```ruby
Order::SendConfirmation.new(order_id: 123).async.call
```

That's it – the operation is enqueued as an ActiveJob and runs in the background. ActiveJob must be available (it ships with Rails).

## Scheduling options

```ruby
# Run on a specific queue
Order::SendConfirmation.new(order_id: 123).async(queue: "mailers").call

# Run after a delay
Order::SendConfirmation.new(order_id: 123).async(in: 5.minutes).call

# Run at a specific time
Order::SendConfirmation.new(order_id: 123).async(at: 1.hour.from_now).call
```

`queue:` takes a non-blank Symbol or String, `in:` a non-negative number of seconds or an `ActiveSupport::Duration`, and `at:` a `Time`, `DateTime`, or `ActiveSupport::TimeWithZone`. `nil` clears a class-level default. Other values raise `ArgumentError` when the option is passed, at the class or at the call.

## Class-level defaults

Set default async options for all instances:

```ruby
class Order::SendConfirmation < Dex::Operation
  async queue: "mailers"

  prop :order_id, Integer

  def perform
    ConfirmationMailer.order(order_id).deliver_now
  end
end

# Uses the "mailers" queue by default
Order::SendConfirmation.new(order_id: 123).async.call

# Runtime options override class defaults
Order::SendConfirmation.new(order_id: 123).async(queue: "urgent").call
```

`in:` and `at:` are mutually exclusive. Because async settings merge across every `async` declaration and inherited defaults, `async in: 5.minutes` followed by `async at: 1.hour.from_now` (or a parent `in:` and a child `at:`) conflict once merged and raise `ArgumentError` at declaration. A class default plus a runtime option that collide raise at the `.async(...)` call. Pass `in: nil` (or `at: nil`) to clear an inherited value. A rejected declaration leaves the class's async settings unchanged.

## Serialization

All properties must be JSON-serializable for async execution. dexkit validates the serialized props and any `meta` at enqueue time – a value the queue can't carry (a model passed to an `Object` prop, `NaN`, a non-String/Symbol hash key, cyclic data) raises `ArgumentError` immediately, naming its path, not when the job runs.

Types that survive the JSON round-trip automatically:

| Type | Serialized as | Deserialized back to |
|---|---|---|
| `String`, `Integer`, `Float`, `Boolean`, `nil` | themselves | themselves |
| `Symbol` | String | Symbol |
| `Time`, `Date`, `DateTime` | ISO 8601 String | parsed back |
| `BigDecimal` | String | BigDecimal |
| `_Ref(Model)` | model ID | found via `Model.find(id)` |
| `Hash`, `Array` | JSON | Hash/Array with coerced values |

You don't need to change your prop types for async – the same operation works for both sync and async calls.

## Trace propagation

Async operations serialize the current `Dex::Trace` and restore it when the job runs. The background execution keeps the same `trace_id`, actor history, and parent ancestry – async is transparent to the trace.

If no trace exists when the job runs, a fresh one starts automatically.

Restored trace frames are history only – they never install an identity in the worker. Authority crosses the queue through the separate identity envelope below.

## Identity transport

By default, the identity installed with `Dex.with_actor` does not cross the queue – the worker runs with no principal. To carry identity across, configure a `principal_loader`:

```ruby
Dex.configure do |config|
  config.principal_loader = ->(descriptor) {
    case descriptor[:type]
    when "user"    then User.find_by(id: descriptor[:id])
    when "api_key" then ApiKey.active.find_by(id: descriptor[:id])
    end
  }
end
```

With a loader configured, enqueues made under `Dex.with_actor` attach a **reduced identity envelope** to the job payload – `{ type:, id: }` only, lookup data, never claims. When the job runs, the worker resolves the envelope through the loader to get a fresh principal, installs it, and re-runs authorization under current policy state. Queued claims never become authority directly:

- The loader returning `nil` is a denial – `Dex::NotAuthorized`, job discarded, never retried (the principal was deleted or revoked).
- A mismatch between the loaded principal's derived descriptor and the queued one is a denial too.
- A loader **exception** propagates raw – an infrastructure failure, retried by ActiveJob like any other error. Revocation and outages never blur.

A `:protected` operation (one with `authorize` declarations) refuses to enqueue when no `principal_loader` is configured – the worker would always fail closed, so the `.async(...).call` raises `ArgumentError` with instructions instead. Enqueue also runs the authorization evaluation up front, so a caller who isn't allowed is denied at enqueue time, before anything hits the queue.

See [Authorization](/operation/authorization) for the full identity and authorization story.

## Enqueue notification

Every successful enqueue fires an `:operation_enqueued` [instrumentation](/tooling/instrumentation) event with the class, queue, schedule, `ticketed:` flag, and – for ticketed enqueues – the ticket's `execution_id`. For fire-and-forget async (no `ticket_class`), this is the only observable moment in-process, so it's the hook for logging or metrics on enqueue.

When ActiveJob reports the enqueue as failed – a `before_enqueue` callback aborted it, or the queue adapter couldn't accept the job – `.async.call` raises `ActiveJob::EnqueueError`, no notification fires, and the pending ticket record (if any) is removed.

## Two strategies

Async has two strategies, selected automatically based on configuration:

| Configuration | Strategy | Payload | Tracking |
|---|---|---|---|
| No `ticket_class` | `DirectJob` (fire-and-forget) | `{ class_name, params }` | None |
| `ticket_class` set | `TicketJob` (full lifecycle) | `{ class_name, record_pk }` | Status, outcome, wait/wait! |

Without `ticket_class`, async is fire-and-forget – the operation is enqueued and runs in the background. You get a ticket handle with the enqueued job, but no status tracking or outcome reconstruction.

With `ticket_class`, the ticket tracks the operation's full lifecycle:

```
pending > running > completed
                  > error
                  > failed
                  > denied
```

```ruby
# With ticket_class configured
Order::SendReport.new(order_id: 123).async.call
# Ticket record: status: "pending"
# → job runs → status: "running"
# → success  → status: "completed"
# → error!   → status: "error"
# → crash    → status: "failed"
# → denial   → status: "denied"
```

See [Installation](/guide/installation#ticket-tracking-optional) for setting up `ticket_class`.

## Ticket

`async.call` returns a `Dex::Operation::Ticket` – a structured handle for tracking the operation.

```ruby
ticket = Order::Fulfill.new(order_id: 123).async.call

ticket.id              # => record PK (integer, UUID, ... from record.id)
ticket.execution_id    # => "op_01J5..." (the execution id string)
ticket.operation_name  # => "Order::Fulfill"
ticket.status          # => "pending"
ticket.job             # => the enqueued ActiveJob instance
ticket.recorded?       # => true (when ticket_class is configured)
```

When `ticket_class` is not configured (fire-and-forget), `ticket.recorded?` returns `false` and only `job` is available. Status tracking, outcome reconstruction, and wait/wait! require a `ticket_class`.

### Predicates

```ruby
ticket.pending?    # status == "pending"
ticket.running?    # status == "running"
ticket.completed?  # status == "completed"
ticket.error?      # status == "error"
ticket.failed?     # status == "failed"
ticket.denied?     # status == "denied"
ticket.terminal?   # completed? || error? || failed? || denied?
```

### Reload

Refresh the ticket from the database:

```ruby
ticket.reload
ticket.status  # => "completed" (if the job finished)
```

### `to_param`

Tickets work directly in Rails path helpers:

```ruby
redirect_to pending_order_path(ticket)  # uses ticket.id
```

### `as_json`

Ready-made JSON for polling endpoints:

```ruby
render json: ticket
# => {
#   "id": 42,
#   "execution_id": "op_01J5...",
#   "name": "Order::Fulfill",
#   "status": "completed",
#   "result": { ... }
# }
```

`failed` tickets are intentionally redacted – exception details stay in logs, not API responses.

### `from_record`

Construct a ticket from any ticket record – useful for polling endpoints and admin dashboards:

```ruby
ticket = Dex::Operation::Ticket.from_record(
  OperationTicket.find(params[:id])
)
ticket.status   # => "completed"
ticket.outcome  # => Ok or Err
```

## Outcome reconstruction

`ticket.outcome` reconstructs `Ok` or `Err` from the ticket's business result – the same types as `.call`. Use `include Dex::Match` for the short names:

```ruby
include Dex::Match

ticket.reload

case ticket.outcome
in Ok(url:)
  redirect_to url
in Err(code:, message:)
  flash[:error] = message
  redirect_to order_path(@order)
else
  # pending, running, or failed – no business outcome
  render :pending
end
```

| Ticket status | `outcome` returns | Rationale |
|---|---|---|
| `completed` | `Ok(result)` | Success – result with symbolized keys |
| `error` | `Err(Dex::Error)` | Business error with symbolized code and details |
| `failed` | `nil` | Infrastructure crash – no business outcome |
| `denied` | raises `Dex::NotAuthorized` | Denial is never a business result |
| `pending` / `running` | `nil` | Not yet resolved |

`outcome` never reloads – call `reload` first if you need fresh data. For a `denied` ticket, `outcome` raises the reconstructed `Dex::NotAuthorized` (operation name, action, reduced actor identity, target descriptor) rather than returning an `Err` – denials never become pattern-matchable business errors. `wait` and `wait!` raise it the same way when they observe a denial. `as_json` for a `denied` ticket exposes nothing beyond the base fields.

## Speculative sync (wait / wait!)

Enqueue an async operation, then wait briefly to see if it finishes. If it completes in time, proceed as if synchronous. If not, fall back to async UX. Requires `ticket_class`.

### `wait` – returns Ok / Err / nil

```ruby
ticket = Order::SendReport.new(order_id: 123).async.call

case ticket.wait(3.seconds)
in Ok(url:)
  redirect_to url
in Err(code:, message:)
  flash[:error] = message
  redirect_to order_path(@order)
else
  redirect_to pending_path(ticket)
end
```

`wait` returns `Ok`, `Err`, or `nil` (timeout). If the operation crashed (infrastructure failure), it raises `Dex::OperationFailed`.

### `wait!` – strict mode (value or exception)

```ruby
ticket = Order::SendReport.new(order_id: 123).async.call
result = ticket.wait!(3.seconds)
redirect_to result[:url]
```

`wait!` returns the unwrapped value on success, raises `Dex::Error` on business error, `Dex::Timeout` on timeout, and `Dex::OperationFailed` on infrastructure crash.

| | Success | Business error | Infra crash | Timeout |
|---|---|---|---|---|
| `call` | `Ok` | `Err` | raises exception | n/a |
| `call!` | value | raises `Dex::Error` | raises exception | n/a |
| `wait!(t)` | value | raises `Dex::Error` | raises `OperationFailed` | raises `Dex::Timeout` |
| `wait(t)` | `Ok` | `Err` | raises `OperationFailed` | `nil` |

### Interval options

```ruby
# Fixed interval (default: 200ms)
ticket.wait(3.seconds)

# Faster polling
ticket.wait(2.seconds, interval: 0.05)

# Exponential backoff
ticket.wait(10.seconds, interval: ->(n) { [0.1 * (2**n), 1.0].min })
```

### Threading note

`wait`/`wait!` block the current thread. For short timeouts (2–5 seconds) this is fine. For high-concurrency scenarios, use client-side polling instead. Timeouts above 10 seconds emit a warning.

## Error handling

If the job fails, the exception propagates normally through ActiveJob's retry mechanism. When `ticket_class` is configured, the ticket captures the outcome:

- Business errors (`error!`) set status to `"error"` with `error_code`, `error_message`, and `error_details`
- Unhandled exceptions set status to `"failed"` with `error_code` (exception class) and `error_message`
- Authorization denials set status to `"denied"` with safe reconstruction data only – see [Identity transport](#identity-transport)

Three exception types cover async error handling:

- **`Dex::Error`** – business errors from `error!`. Same as sync
- **`Dex::OperationFailed`** – infrastructure crashes (inherits `StandardError`, not `Dex::Error`). Exposes `operation_name`, `exception_class`, `exception_message`
- **`Dex::Timeout`** – wait deadline exceeded (inherits `StandardError`, not `Dex::Error`). Exposes `timeout`, `ticket_id`, `operation_name`

These are categorically distinct – `rescue Dex::Error` never catches crashes or timeouts.

## `async.call!` is not a thing

`async.call` returns a `Ticket`. There is no `async.call!` – the raw-value-or-raise choice happens at retrieval time via `ticket.wait!`:

```ruby
op.async.call!   # => NoMethodError (prescriptive message)
```

For async, use `wait`/`wait!` on the ticket to get the same `call`/`call!` semantics on the eventual outcome.
