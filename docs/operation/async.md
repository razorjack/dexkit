---
description: "Dex::Operation runs background jobs through Active Job. Choose a queue, restore the caller's identity and track results with stored tickets."
---

# Async

Use `async.call` to enqueue an operation. It returns a ticket when enqueue succeeds. Configure a ticket store if you need to check the status or retrieve the result later.

## Basic usage

```ruby
Order::SendConfirmation.new(order_id: 123).async.call
```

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

Set defaults on the operation class.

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

Choose either `in:` or `at:`. Dex combines inherited settings, class declarations and options on the call. If the class sets `in:`, use `async(in: nil, at: time)` to change to a fixed time.



A conflict raises `ArgumentError` when you declare the setting or call `async`. A rejected declaration leaves earlier settings intact.

## Serialization

Dex serializes the inputs for the job and reconstructs them in the worker. The worker rebuilds each prop from JSON, so the value `perform` receives must be the value you passed. The following types have built-in conversions.

| Type | Serialized as | Deserialized back to |
|---|---|---|
| `String`, `Integer`, `Float`, `_Boolean`, `nil` | themselves | themselves |
| `Symbol` | String | Symbol |
| `Time`, `DateTime` | ISO 8601 String with nanoseconds | parsed back |
| `Date` | ISO 8601 date | parsed back |
| `BigDecimal` | String, including `Infinity` | BigDecimal |
| `_Ref(Model)` | model ID | loaded by ID, within the authorized scope if configured |
| `_Array(...)`, `_Nilable(...)` of the above | JSON | each element converted back |

Any other type – `Hash`, a bare `Array`, `_Hash`, `_Union` and the rest – reaches the worker exactly as JSON parses it. Its value must already be JSON data: String keys, and only Strings, numbers, booleans, `nil`, Arrays and Hashes inside.

`async.call` checks every value before it enqueues and raises `ArgumentError` naming the prop and the path to the problem. It rejects:

- values that JSON can't carry back unchanged, such as a bare `Array` of models (they would arrive as Hashes), a Symbol key (it would arrive as a String) or a `DateTime` in a `Date` prop
- a `_Ref` record without an ID, which the worker couldn't load
- a value that the prop's coercion block would change when the worker constructs the operation again – `{ |cents| cents * 100 }` turns 500 into 50000. A block that returns already-coerced input unchanged, such as `{ |email| email.strip.downcase }`, passes

```ruby
class Order::Export < Dex::Operation
  prop :options, Hash
end

Order::Export.new(options: { format: :csv }).async.call
# => ArgumentError: Order::Export cannot be enqueued: prop :options
#    (Hash) holds Symbols at $.options, which come back from JSON as
#    Strings. ...
```

Use `{ "format" => "csv" }`, or declare typed props such as `prop :format, Symbol`.

## Trace propagation

Dex saves the current [trace](/operation/tracing) with the job. The worker restores that history or starts a new trace if there wasn't one. A trace records who started the work. The worker needs a principal loader to act on that person's behalf.

## Identity transport

Configure `principal_loader` to look up the principal when the job runs.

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

When a principal is present, Dex sends its type and ID. If the loader returns `nil` or finds an object with a different descriptor, Dex denies the job without retrying. An exception from the loader propagates so the job backend can retry.

For a protected operation, missing loader configuration raises `ArgumentError` at enqueue. Dex checks [authorization](/operation/authorization) before enqueue and again in the worker.

## Retries

A business error from `error!` is the operation's answer, so the job ends there: Dex discards it instead of letting the backend retry it. A denial is discarded the same way. Any other exception propagates to the job backend.

Declare `retries` for operations that talk to flaky services. Dex re-enqueues the job on the same queue after the wait.

```ruby
class Order::SyncToErp < Dex::Operation
  retries 5, wait: ->(attempt) { 2**attempt }

  prop :order, _Ref(Order)

  def perform
    Erp::Client.new.push(order)
  end
end
```

| `wait:` | Delay before retry number `attempt` |
|---|---|
| omitted | `2**(attempt - 1)` seconds |
| a number | that many seconds |
| a Proc | the Proc's result for `attempt` |

Each retry is a new job, so the backend records the failed run as a success. Dex emits [`:operation_retrying`](/tooling/instrumentation) with the class, `execution_id`, attempt number, delay and exception for every retried run. After the last retry the exception reaches the backend, which applies its own retry policy. A stored ticket goes back to `"pending"` while a retry waits, and to `"failed"` after the last attempt.

`retries` applies only to async runs. Subclasses inherit it and can declare their own.

## Enqueue notification

A successful enqueue emits [`:operation_enqueued`](/tooling/instrumentation) with the class, queue, schedule and `ticketed:` flag. A stored ticket also supplies `execution_id`.

If Active Job reports failure, for example when `before_enqueue` aborts, `async.call` raises `ActiveJob::EnqueueError`. Dex removes any pending ticket record and skips the enqueue notification.

## Choosing whether to store tickets

| Configuration | Strategy | Payload | Tracking |
|---|---|---|---|
| No `ticket_class` | `DirectJob` (fire-and-forget) | `{ class_name, params }` | None |
| `ticket_class` set | `TicketJob` (full lifecycle) | `{ class_name, record_pk }` | Status, outcome, wait/wait! |

The worker runs the class named by `class_name` only if it is a `Dex::Operation` subclass. Any other constant raises `ArgumentError`, and a ticket records `"failed"`.

Configure `ticket_class` to track status changes and store the result.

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

The returned `Dex::Operation::Ticket` provides access to the job and, when configured, its stored record.

```ruby
ticket = Order::Fulfill.new(order_id: 123).async.call

ticket.id              # => record PK (integer, UUID, ... from record.id)
ticket.execution_id    # => "op_01J5..." (the execution id string)
ticket.operation_name  # => "Order::Fulfill"
ticket.status          # => "pending"
ticket.job             # => the enqueued ActiveJob instance
ticket.recorded?       # => true (when ticket_class is configured)
```

Without `ticket_class`, `recorded?` returns false. You can inspect `job`, but methods that require a record, including `outcome`, raise `ArgumentError`.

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

Use `reload` to read the latest status.

```ruby
ticket.reload
ticket.status  # => "completed" (if the job finished)
```

### `to_param`

Pass the ticket to Rails path helpers.

```ruby
redirect_to pending_order_path(ticket)  # uses ticket.id
```

### `as_json`

A polling endpoint can return `ticket.as_json`.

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

Wrap a previously loaded record to check a job in another request.

```ruby
ticket = Dex::Operation::Ticket.from_record(
  OperationTicket.find(params[:id])
)
ticket.status   # => "completed"
ticket.outcome  # => Ok or Err
```

## Outcome reconstruction

`outcome` reads the in-memory ticket record. It returns `Ok` for a completed job, `Err` for a business error and `nil` for pending, running or failed jobs. A denied ticket raises `Dex::NotAuthorized`.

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
  ticket.failed? ? render(:failed) : render(:pending)
end
```

| Ticket status | `outcome` returns | Rationale |
|---|---|---|
| `completed` | `Ok(result)` | Success – result with symbolized keys |
| `error` | `Err(Dex::Error)` | Business error with symbolized code and details |
| `failed` | `nil` | Unhandled exception |
| `denied` | raises `Dex::NotAuthorized` | Denial is never a business result |
| `pending` / `running` | `nil` | Not yet resolved |

Call `reload` first if another process might have updated the record. A denial also raises from `wait` and `wait!`. The JSON representation of a denied ticket contains only the base fields.

## Waiting for a result {#speculative-sync-wait-wait}

A controller can wait briefly for a stored ticket. If the job finishes in time, return its result. Otherwise return a polling URL. The job continues after the wait expires.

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

`wait` returns `nil` on timeout. A failed job raises `Dex::OperationFailed`.

### Waiting with `wait!` {#wait-strict-mode-value-or-exception}

```ruby
ticket = Order::SendReport.new(order_id: 123).async.call
result = ticket.wait!(3.seconds)
redirect_to result[:url]
```

`wait!` returns the unwrapped value on success. A business error raises `Dex::Error`, a timeout raises `Dex::Timeout` and a failed job raises `Dex::OperationFailed`.

| | Success | Business error | Failed job | Timeout |
|---|---|---|---|---|
| `call` | `Ok` | `Err` | raises exception | n/a |
| `call!` | value | raises `Dex::Error` | raises exception | n/a |
| `wait!(t)` | value | raises `Dex::Error` | raises `Dex::OperationFailed` | raises `Dex::Timeout` |
| `wait(t)` | `Ok` | `Err` | raises `Dex::OperationFailed` | `nil` |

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

Both methods block the calling thread. Prefer polling for long jobs so a request doesn't occupy a thread while waiting.

## Error handling

Business errors and denials end the job. Other exceptions follow [`retries`](#retries), then the job backend's retry policy. Stored tickets distinguish three outcomes when the operation doesn't succeed.

- Business errors (`error!`) set status to `"error"` with `error_code`, `error_message`, and `error_details`
- Unhandled exceptions set status to `"failed"` with `error_code` (exception class) and `error_message`
- Authorization denials set status to `"denied"` with safe reconstruction data only – see [Identity transport](#identity-transport)

Rescue `Dex::Error` to handle business errors alone. `Dex::OperationFailed` exposes `operation_name`, `exception_class` and `exception_message`. `Dex::Timeout` exposes `timeout`, `ticket_id` and `operation_name`. Handle `Dex::NotAuthorized` separately.

To raise on a stored business error, use `ticket.wait!`. There is no `async.call!`.
