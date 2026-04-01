---
description: Dex::Operation safe mode — call operations and get Ok or Err results for pattern matching instead of raised exceptions.
---

# Ok / Err

Call `.safe.call` on any operation to get an `Ok` or `Err` result instead of a raised exception. The real payoff is pattern matching – you can destructure the outcome in a `case/in` block and handle each case cleanly.

## Pattern matching

```ruby
result = Order::Place.new(customer: 42, product: 7, quantity: 2).safe.call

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
result = Order::Place.new(customer: 42, product: 7, quantity: 2).safe.call

result.ok?     # => true
result.error?  # => false
result.value   # => the return value from perform
result.value!  # => same as .value (just returns it)
```

## Err

Returned when the operation calls `error!` or a `rescue_from` mapping triggers. Wraps the `Dex::Error`.

```ruby
result = Order::Place.new(customer: 42, product: 7, quantity: 2).safe.call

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
    op = Order::Place.new(
      customer: current_user.id,
      product: params[:product_id],
      quantity: params[:quantity]
    )

    case op.safe.call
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
op = Order::Place.new(
  customer: customer_id,
  product: product_id,
  quantity: 1
)
order_result = op.safe.call
return if order_result.error?

Order::SendConfirmation.call(order_id: order_result.value.id)
```

For fire-and-forget calls where you just want exceptions to propagate, the regular `.call` is simpler.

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

case Order::Place.new(
  customer: 42, product: 7, quantity: 2
).safe.call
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
case Order::Place.new(
  customer: 42, product: 7, quantity: 2
).safe.call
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

This works automatically with `safe.call` and `ticket.wait` – no opt-in needed.

Note that `case/in` exhaustiveness is a **runtime** check – Ruby raises `NoMatchingPatternError` when an unmatched value is actually encountered, not at definition time. It catches bugs the moment they happen in a running app or test, but it won't flag a missing branch that never executes. Review your declared error codes to make sure every branch is covered.
