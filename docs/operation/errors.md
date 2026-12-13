---
description: Dex::Operation error handling — declare error codes, halt with error!, rescue exceptions, and let transactions roll back automatically.
---

# Error Handling

Operations provide structured error handling through `error!`, `success!`, and `rescue_from`. All of these integrate with transactions (errors roll back) and the [Call & Results](/operation/calling-convention) convention (errors become `Err` in `call`, raise in `call!`).

## error!

Halts execution and raises `Dex::Error` to the caller. If a transaction is active, it's rolled back.

```ruby
class Employee::Onboard < Dex::Operation
  prop :email, String

  def perform
    error!(:email_taken, "This email is already in use") if Employee.exists?(email: email)
    Employee.create!(email: email)
  end
end
```

The full signature:

```ruby
error!(code, message = nil, details: nil)
```

- **code** (Symbol) – a machine-readable error identifier
- **message** (String) – optional human-readable description; defaults to the code as a string
- **details** (Hash) – optional structured data about the error

```ruby
error!(:validation_failed, "Invalid input",
  details: { field: "email", reason: "bad format" })
```

The caller receives a `Dex::Error` with `.code`, `.message`, and `.details`:

```ruby
begin
  Employee::Onboard.new(email: "taken@example.com").call!
rescue Dex::Error => e
  e.code     # => :email_taken
  e.message  # => "This email is already in use"
  e.details  # => nil
end
```

## success!

Halts execution with a successful result. The transaction is committed. Code after `success!` is never reached.

```ruby
class Order::Charge < Dex::Operation
  prop :amount, Integer

  def perform
    return error!(:invalid_amount) if amount <= 0

    charge = Stripe::Charge.create(amount: amount)
    success!(charge_id: charge.id, status: "paid")

    # never reached
  end
end

result = Order::Charge.new(amount: 100).call!
# => { charge_id: "ch_123", status: "paid" }
```

You can pass a positional value, keyword arguments (becomes a Hash), or nothing:

```ruby
success!(42)                          # returns 42
success!(name: "Alice", age: 30)     # returns { name: "Alice", age: 30 }
success!                              # returns nil
```

## Declared error codes

You can declare which error codes an operation is allowed to raise. This catches typos and documents intent:

```ruby
class Employee::Onboard < Dex::Operation
  error :email_taken, :invalid_email

  def perform
    error!(:email_takn)
    # => ArgumentError: Employee::Onboard called error! with undeclared
    #    code :email_takn. Declared codes: [:email_taken, :invalid_email].
    #    Declare it with `error :email_takn` or use a declared code.
  end
end
```

When error codes are declared, calling `error!` with an undeclared code raises `ArgumentError` immediately – a programming mistake caught at runtime. If no codes are declared, any code is allowed.

::: warning Declaring your first code switches `error!` to strict mode
`error!` accepts any code until the operation declares its first error code – or its first guard, since guards auto-declare their name as a code. From that point on, `error!` rejects any undeclared code. So adding a guard, or one `error :x` declaration, can make previously-fine `error!(:ad_hoc)` calls start raising `ArgumentError`. Declare every code the operation uses.
:::

### Default messages

Declare a default message alongside a code so `error!(:code)` doesn't have to repeat the copy at every call site:

```ruby
class Order::Refund < Dex::Operation
  error :not_found, "No such order"
  error :already_refunded, "This order was already refunded"

  def perform
    error!(:not_found) # message defaults to "No such order"
  end
end
```

An explicit message at the call site (`error!(:not_found, "…")`) still wins. A subclass redeclaring the code with a new message overrides the inherited one. Messages are declared one code at a time – `error :a, :b, "msg"` raises `ArgumentError`. The multi-code form `error :a, :b` (no message) is unchanged.

`error!(code)` without a message picks the first of:

1. the nearest `error code, "message"` declaration, in this class or an ancestor;
2. the message of the guard that currently owns the code. A subclass guard that replaces an inherited one without a message has none, so the parent guard's text does not come back;
3. the code as a string.

A failing guard reports its own message first, then the declared message, then the code; `callable`, `explain`, and the actual `Err` agree. A `rescue_from` message applies only to the exceptions its handler converts (a handler without `message:` uses the exception's message), so `error!(code)` never borrows it.

### The full error catalog

`contract.error_definitions` is the complete public error catalog: every code the operation can produce, whatever declared it – `error`, a guard, or a `rescue_from` mapping:

```ruby
class Order::Refund < Dex::Operation
  error :not_found, "No such order"

  guard :already_refunded, "This order was already refunded" do
    order.refunded?
  end

  rescue_from Stripe::APIError,
    as: :provider_error, message: "Stripe is unavailable"
end

Order::Refund.contract.error_definitions
# => [
#   { code: :not_found, message: "No such order",
#     sources: [:declared], ambiguous: false },
#   { code: :already_refunded, message: "This order was already refunded",
#     sources: [:guard], ambiguous: false },
#   { code: :provider_error, message: "Stripe is unavailable",
#     sources: [:rescue], ambiguous: false }
# ]
```

Each entry carries the code, its static message, and every source it's reachable from (`:declared`, `:guard`, `:rescue`). When a code appears in several places, the sources merge into one entry; an explicit `error code, "message"` declaration wins the message, nearest declaration first. Without one, the candidates are the effective guard's message and the `rescue_from` messages. A single distinct candidate is reported; conflicting ones give `message: nil` and `ambiguous: true` – declare the message explicitly to resolve it. A code reachable only through `rescue_from` appears in the catalog but is not added to `contract.errors`, so `error!` still rejects it in strict mode.

The catalog is what [Kiosk](/tooling/kiosk) error projections are built from – the declarative answer to "what can this operation say when it fails".

See also [Contracts](/operation/contracts) for introspecting declared errors.

## rescue_from

Maps third-party exceptions to structured `Dex::Error` codes. No more boilerplate `begin/rescue/error!` blocks:

```ruby
class Order::Charge < Dex::Operation
  rescue_from Stripe::CardError, as: :card_declined
  rescue_from Stripe::RateLimitError, as: :rate_limited
  rescue_from Stripe::APIError,
    as: :provider_error, message: "Stripe is unavailable"

  def perform
    Stripe::Charge.create(amount: amount, source: token)
  end
end
```

Multiple exception classes can share the same code:

```ruby
rescue_from Net::OpenTimeout, Net::ReadTimeout, as: :timeout
```

### Options

| Option | Required | Description |
|---|---|---|
| `as:` | yes | The `Dex::Error` code (Symbol) |
| `message:` | no | Overrides the original exception's message |

### Behavior

- The original exception is available in `details[:original]`
- Only `StandardError` descendants can be registered. The layer rescues `StandardError`, so signals and other non-`StandardError` exceptions can never be caught – declaring them raises `ArgumentError`. `Dex::Error` (and subclasses) also raise: business errors are already results, so declare the code with `error` and use `error!` instead
- `Dex::Error` (from `error!`) passes through untouched – `rescue_from` never intercepts it
- `Dex::NotAuthorized` can never be caught – denials always propagate, from `call` and `call!` alike, and declaring a handler for it raises `ArgumentError`. Handle denials at the boundary (controller, Kiosk, worker), not inside the operation. See [Authorization](/operation/authorization)
- Unregistered exceptions propagate normally
- Works naturally with `call` and transactions
- Handlers inherit from parent classes; the most specific matching handler wins, regardless of declaration order. Re-declaring the same exception class overrides the earlier handler, so subclasses can replace inherited mappings

```ruby
include Dex::Match

case Order::Charge.new(amount: 100).call
in Ok
  # charge succeeded
in Err(code: :card_declined, message:)
  notify_user(message)
in Err(code:)
  retry_later   # :rate_limited, :provider_error
end
```

## Dex::Error

All operation errors are `Dex::Error` instances. They support pattern matching:

```ruby
begin
  Employee::Onboard.new(email: "taken@example.com").call!
rescue Dex::Error => e
  case e
  in { code: :email_taken }
    flash[:error] = "Email already registered"
  in { code: :invalid_email, message: }
    flash[:error] = message
  end
end
```

## Dex::OperationFailed

Raised by [`wait`/`wait!`](/operation/async#speculative-sync-wait-wait) when an async operation crashed with an infrastructure failure (ticket status `"failed"`). Inherits from `StandardError`, not `Dex::Error` – crashes are categorically different from business errors.

```ruby
begin
  ticket.wait!(3.seconds)
rescue Dex::OperationFailed => e
  e.operation_name    # => "Order::Fulfill"
  e.exception_class   # => "RuntimeError"
  e.exception_message # => "connection refused"
end
```

## Dex::Timeout

Raised by [`wait!`](/operation/async#wait-strict-mode-value-or-exception) when the timeout expires without the operation completing. Inherits from `StandardError`, not `Dex::Error`.

```ruby
begin
  ticket.wait!(3.seconds)
rescue Dex::Timeout => e
  e.timeout        # => 3.0
  e.ticket_id      # => the ticket record's PK (from ticket.id)
  e.operation_name # => "Order::Fulfill"
end
```

The three exception types are categorically distinct:

| Exception | Represents | Inherits |
|---|---|---|
| `Dex::Error` | Business error (`error!`) | `StandardError` |
| `Dex::OperationFailed` | Infrastructure crash | `StandardError` |
| `Dex::Timeout` | Wait deadline exceeded | `StandardError` |

`rescue Dex::Error` never catches crashes or timeouts.
