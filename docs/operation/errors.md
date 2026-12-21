---
description: "Dex::Operation reports business errors by code, message and details. Stop a call early or map exceptions to declared errors."
---

# Error Handling

Use `error!` when the caller can handle a business failure such as insufficient stock. Declare the error code on the operation so callers can discover it through the [contract](/operation/contracts).

## error!

`error!` stops the operation and rolls back its transaction. `call` returns an `Err`. `call!` raises `Dex::Error`.

```ruby
class Employee::Onboard < Dex::Operation
  prop :email, String

  def perform
    error!(:email_taken, "This email is already in use") if Employee.exists?(email: email)
    Employee.create!(email: email)
  end
end
```

The method accepts an optional message and details.

```ruby
error!(code, message = nil, details: nil)
```

- **code** (Symbol) – a machine-readable error identifier
- **message** (String) – optional text that overrides the [default message](#default-messages)
- **details** (Hash) – optional structured data about the error

```ruby
error!(:validation_failed, "Invalid input",
  details: { field: "email", reason: "bad format" })
```

With `call!`, rescue `Dex::Error` to read `code`, `message` and `details`.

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

`success!` ends `perform` early with a successful value. Dex still runs the remaining success callbacks and can commit the transaction.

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

Pass one value or use keyword arguments to return a hash. With no arguments, `success!` returns `nil`.

```ruby
success!(42)                          # returns 42
success!(name: "Alice", age: 30)     # returns { name: "Alice", age: 30 }
success!                              # returns nil
```

## Declared error codes

Declare the errors callers should expect.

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

Until the first declaration, `error!` accepts any code. Once an operation declares a code through `error`, `guard` or `rescue_from`, using an undeclared code raises `ArgumentError`.

### Errors from nested operations

The same check covers a `Dex::Error` that leaves `perform` some other way, such as a nested `call!` or a direct `raise`. When the code isn't declared, Dex raises `ArgumentError` instead of returning an `Err` that the contract doesn't list. Codes from `rescue_from` handlers count as declared.

```ruby
class Order::Place < Dex::Operation
  prop :order, _Ref(Order)
  error :payment_declined

  def perform
    Inventory::Reserve.new(order: order).call!  # raises :out_of_stock
    # => ArgumentError: Order::Place let Dex::Error :out_of_stock escape
    #    from perform (a nested call! or a raised Dex::Error), but
    #    declares only [:payment_declined]. ...
  end
end
```

Declare the code with `error :out_of_stock` to pass it through, or rescue it and call `error!` with a code of your own. That code needs a declaration too: `error :payment_declined, :unavailable`.

```ruby
def perform
  Inventory::Reserve.new(order: order).call!
rescue Dex::Error => e
  error!(:unavailable, e.message) if e.code == :out_of_stock
  raise
end
```

An operation without declarations passes every code through.

### Default messages

Give a code a default message to use at each call site.

```ruby
class Order::Refund < Dex::Operation
  error :not_found, "No such order"
  error :already_refunded, "This order was already refunded"

  def perform
    error!(:not_found) # message defaults to "No such order"
  end
end
```

A message passed to `error!` takes precedence. Without one, Dex tries the following sources in order.

1. The nearest `error` declaration with a message, starting on this class and continuing up its ancestors.
2. The current guard's message. Overriding a guard without a message removes the inherited text.
3. The code as a string.

When a guard fails, its own message comes first, followed by the declared message and the code. A `rescue_from` message applies only when that handler converts an exception. Without `message:`, the handler uses the exception's message.

### Error definitions {#the-full-error-catalog}

`contract.error_definitions` lists errors declared by `error`, `guard` and `rescue_from`.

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

[Kiosks](/tooling/kiosk) use these definitions to select which errors callers may see.

See also [Contracts](/operation/contracts) for introspecting declared errors.

## rescue_from

Use `rescue_from` to map an exception from a dependency to a business error your callers already handle.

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

Several exceptions can map to the same code.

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
- Both `call` and `call!` propagate `Dex::NotAuthorized`. Declaring a handler for it raises `ArgumentError`. Handle denials at the boundary (controller, Kiosk, worker), not inside the operation. See [Authorization](/operation/authorization)
- Unregistered exceptions propagate normally

- Dex selects the most specific matching handler, regardless of declaration order. A subclass can replace an inherited handler by declaring the same exception class.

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

`Dex::Error` represents a business failure. Match it by code or inspect its fields.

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

Handle each failure according to what happened.

| Exception | Represents | Inherits |
|---|---|---|
| `Dex::Error` | Business error (`error!`) | `StandardError` |
| `Dex::OperationFailed` | Infrastructure crash | `StandardError` |
| `Dex::Timeout` | Wait deadline exceeded | `StandardError` |

`rescue Dex::Error` never catches crashes or timeouts.
