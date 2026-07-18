---
description: Dex::Operation call & results – call returns Ok/Err for pattern matching, call! returns the raw value or raises. Covers the fire-and-forget warning.
---

# Call & Results

Every operation has two entry points:

- `.call` – returns `Ok` or `Err`. Pattern-match or branch on `.ok?`. This is the default path.
- `.call!` – returns the raw value on success or raises `Dex::Error` on failure. Use when you want exceptions.

Build an operation with `new`, then call it:

```ruby
Order::Place.new(customer: 42, product: 7).call      # => Ok or Err
Order::Place.new(customer: 42, product: 7).call!     # => raw value or raises
```

`.call` captures **only** `Dex::Error` into `Err`. Every other exception propagates normally, just like it would from `.call!`.

`.meta` and `.async` compose onto the instance the same way:

```ruby
Order::Place.new(customer: 42).meta(request_id: "r_1").call
Order::Place.new(customer: 42).async(queue: :low).call   # => Ticket
```

For one-off calls with no chaining, `.call(kwargs)` and `.call!(kwargs)` are class-level shortcuts for `.new(kwargs).call` / `.new(kwargs).call!`:

```ruby
Order::Place.call(customer: 42, product: 7)    # same as .new(...).call
Order::Place.call!(customer: 42, product: 7)   # same as .new(...).call!
```

## call_serialized

When you have a string-keyed hash – a webhook body, a queue message, a row from a JSON column – `call_serialized` coerces the values to the declared prop types and runs the operation:

```ruby
Order::Place.call_serialized("customer" => 42, "product" => 7, "quantity" => 2)
# => Ok / Err, same as .call
```

Symbol keys work too, and keys not in the input are left to fall through to ambient context or prop defaults. Useful for generic "execute by name from JSON" dispatch – admin tooling, replay-from-log, webhook endpoints.

The boundary is hardened for untrusted input. `Dex::InvalidInput` is raised for:

- **Unknown keys** – `"typo" => 2` raises with the allowed key list and a `path` (`$.typo`)
- **Duplicate String/Symbol keys** – `"count" => 1, :count => 2` is rejected, never silently merged
- **Non-String/Symbol keys** – `42 => 1` raises
- **Unparseable values** – `"date" => "not-a-date"` raises naming the prop and the expected type

All of these are value-blind: the error message never echoes the input value, so hostile payloads can't reflect content into logs or responses. A value that parses but doesn't match the declared type raises `Literal::TypeError`, the same failure mode as passing bad kwargs to `.call`.

`call_serialized!` is the strict twin: it returns the raw value or raises `Dex::Error`, mirroring the `call` / `call!` duality (same coercion and unknown-key rules):

```ruby
Order::Place.call_serialized!("customer" => 42, "product" => 7)
# => raw value, or raises Dex::Error
```

Both methods exist on `Dex::Func` too.

## Fire-and-forget warning

If you ignore the return value of `.call` and the operation fails, the `Err` is silently dropped. Your background error tracker never sees it.

```ruby
Order::Place.new(customer: 1, product: 7).call   # ignored Err – silent failure
```

For fire-and-forget code that should raise on failure – background jobs, cron tasks, after_commit hooks – use `call!`:

```ruby
Order::Place.new(customer: 1, product: 7).call!  # raises Dex::Error – Sentry catches it
```

The rule is simple: if you're going to use the return value, `call`. If you're going to ignore it, `call!`.

## Pattern matching

```ruby
result = Order::Place.new(customer: 42, product: 7, quantity: 2).call

case result
in Ok[order]
  puts "Order ##{order.id} placed!"
in Err(code: :out_of_stock)
  puts "Product is out of stock"
in Err(code:, message:)
  puts "Error #{code}: #{message}"
end
```

`Ok` and `Err` are available without prefix inside operations and forms. In other contexts (controllers, POROs), `include Dex::Match` to get the short names.

Two deconstruct forms are supported:

- **Hash** `Ok(key:)` – forwards to the value's `deconstruct_keys`, so you destructure the value's contents directly
- **Array** `Ok[value]` – binds the entire value as one variable

```ruby
case result
in Ok(order_id:, total:)   # hash – destructure into the value
  redirect_to order_path(order_id)
in Ok[value]               # array – grab the whole thing
  render json: value
end
```

`Err` supports both forms too: `Err(code:, message:, details:)` for named fields, `Err[error]` for the raw `Dex::Error` instance.

## Ok

Returned when the operation succeeds. Wraps the return value.

```ruby
result = Order::Place.new(customer: 42, product: 7, quantity: 2).call

result.ok?     # => true
result.error?  # => false
result.value   # => the return value from perform
result.value!  # => same as .value (just returns it)
result.error   # => nil (symmetric with Err#error)
```

`Ok` and `Err` both respond to `error`, so uniform handling like `result.error&.code` works on either branch without a `NoMethodError` on the success path.

## Err

Returned when the operation calls `error!` or a `rescue_from` mapping triggers. Wraps the `Dex::Error`.

```ruby
result = Order::Place.new(customer: 42, product: 7, quantity: 2).call

result.ok?      # => false
result.error?   # => true
result.value    # => nil
result.value!   # => raises the original Dex::Error
result.code     # => :out_of_stock
result.message  # => "out_of_stock"
result.details  # => nil or Hash
```

## In controllers

`include Dex::Match` in your controller (or `ApplicationController`) to use `Ok` / `Err` without prefix:

```ruby
class OrdersController < ApplicationController
  include Dex::Match

  def create
    case Order::Place.new(
      customer: current_user.id,
      product: params[:product_id],
      quantity: params[:quantity]
    ).call
    in Ok[order]
      redirect_to order_path(order.id)
    in Err(code: :out_of_stock, message:)
      flash[:error] = message
      render :new
    end
  end
end
```

## Composing operations

```ruby
order_result = Order::Place.new(
  customer: customer_id,
  product: product_id,
  quantity: 1
).call
return if order_result.error?

Order::SendConfirmation.new(order_id: order_result.value.id).call!
```

## Async

`async.call` returns a `Ticket` – it neither returns `Ok`/`Err` nor raises. There is no `async.call!`: the safe-vs-strict choice happens at retrieval time via `ticket.wait` / `ticket.wait!`, which already follows this convention.

```ruby
ticket = Order::Place.new(customer: 42).async.call

outcome = ticket.wait(3.seconds)    # => Ok / Err / nil (nil on timeout)
value   = ticket.wait!(3.seconds)   # => raw value or raises
```

Calling `ticket.wait!` gives you the exact same semantics as `call!` – raw value or raise.

## Exhaustive matching

`case/in` is exhaustive – if no branch matches, Ruby raises `NoMatchingPatternError`. `Ok` and `Err` include rich `inspect` output that makes the crash immediately actionable: the operation name, the error code, message, and all declared error codes.

```ruby
class Order::Place < Dex::Operation
  error :out_of_stock, :payment_failed, :fraud_detected
  # ...
end
```

Handle all three – runs cleanly:

```ruby
include Dex::Match

case Order::Place.new(customer: 42, product: 7, quantity: 2).call
in Ok[order]
  redirect_to order_path(order.id)
in Err(code: :out_of_stock)
  flash[:error] = "Product is out of stock"
  render :new
in Err(code: :payment_failed, message:)
  flash[:error] = message
  render :new
in Err(code: :fraud_detected)
  redirect_to suspended_path
end
```

Forget `:fraud_detected` – crashes with:

```
#<Dex::Err(Order::Place) :fraud_detected>
  declared: [:out_of_stock, :payment_failed, :fraud_detected]
  (NoMatchingPatternError)
```

You see the operation, the code you got, and every code you could handle. The fix is obvious – add `in Err(code: :fraud_detected)`.

Use a wildcard `in Err` branch as a catch-all when you don't need per-code handling:

```ruby
case Order::Place.new(customer: 42, product: 7, quantity: 2).call
in Ok[order]
  redirect_to order_path(order.id)
in Err(code: :out_of_stock)
  flash[:error] = "Product is out of stock"
  render :new
in Err(code:, message:)
  flash[:error] = message
  render :new
end
```

This works automatically with `call` and `ticket.wait` – no opt-in needed.

Note that `case/in` exhaustiveness is a **runtime** check – Ruby raises `NoMatchingPatternError` when an unmatched value is actually encountered, not at definition time. It catches bugs the moment they happen in a running app or test, but it won't flag a missing branch that never executes. Review your declared error codes to make sure every branch is covered.
