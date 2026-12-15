---
description: "Dex::Operation.call returns Ok or Err for a business result. Use call! to get the value or raise the business error."
---

# Call & Results

Use `call` if you plan to inspect the result. Use `call!` if you want the return value and a business error should interrupt the caller.

```ruby
Order::Place.new(customer: 42, product: 7).call      # => Ok or Err
Order::Place.new(customer: 42, product: 7).call!     # => raw value or raises
```

`.call` captures **only** `Dex::Error` into `Err`. Every other exception propagates normally, just like it would from `.call!`.

Configure metadata or background execution on the instance.

```ruby
Order::Place.new(customer: 42, product: 7).meta(request_id: "r_1").call
Order::Place.new(customer: 42, product: 7).async(queue: :low).call   # => Ticket
```

You can also pass the arguments directly to the class methods.

```ruby
Order::Place.call(customer: 42, product: 7)    # same as .new(...).call
Order::Place.call!(customer: 42, product: 7)   # same as .new(...).call!
```

## call_serialized

Pass a hash from JSON, a queue message or a stored request to `call_serialized`. Dex converts the values to the declared prop types before calling the operation.

```ruby
Order::Place.call_serialized("customer" => 42, "product" => 7, "quantity" => 2)
# => Ok / Err, same as .call
```

Keys may be strings or symbols. Omitted props can use defaults or context. These inputs raise `Dex::InvalidInput`.

- **Unknown keys** – `"typo" => 2` raises with the allowed key list and a `path` (`$.typo`)
- **Duplicate String/Symbol keys** – `"count" => 1, :count => 2` is rejected, never silently merged
- **Non-String/Symbol keys** – `42 => 1` raises
- **Unparseable values** – `"date" => "not-a-date"` raises naming the prop and the expected type

These diagnostics include a path and omit the submitted value. If conversion succeeds but the result fails the constructor's type check, `Literal::TypeError` can still include the value.

`call_serialized!` uses the same input rules and raises on business errors.

```ruby
Order::Place.call_serialized!("customer" => 42, "product" => 7)
# => raw value, or raises Dex::Error
```

Both methods exist on `Dex::Func` too.

## Handling errors in jobs

If a job ignores the `Err` returned by `call`, the queue can mark the job successful even though the operation failed.

```ruby
Order::Place.new(customer: 1, product: 7).call   # ignored Err – silent failure
```

Use `call!` when you want the job backend to see that failure.

```ruby
Order::Place.new(customer: 1, product: 7).call!  # raises on business errors
```

## Pattern matching

Operations and forms already include `Dex::Match`. Include it in other classes to use `Ok` and `Err` without a prefix.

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

The two patterns bind different values.

- **Hash** `Ok(key:)` – forwards to the value's `deconstruct_keys`, so you destructure the value's contents directly
- **Array** `Ok[value]` – binds the entire value as one variable

```ruby
case result
in Ok(order_id:, total:)   # hash – destructure into the value
  redirect_to order_path(order_id)
in Ok[value]               # bind the whole value
  render json: value
end
```

`Err` supports both forms too: `Err(code:, message:, details:)` for named fields, `Err[error]` for the raw `Dex::Error` instance.

## Ok

An `Ok` wraps the value returned by the operation.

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

An `Err` wraps a `Dex::Error` from `error!` or a `rescue_from` mapping.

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

Include `Dex::Match` in the controller or `ApplicationController` to use `Ok` and `Err` directly.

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

A successful `async.call` returns a ticket. Enqueue can still raise, for example if Active Job rejects the job. There is no `async.call!`. Choose how to retrieve the result when you wait on a stored ticket.

```ruby
ticket = Order::Place.new(customer: 42, product: 7).async.call

outcome = ticket.wait(3.seconds)    # => Ok / Err / nil (nil on timeout)
value   = ticket.wait!(3.seconds)   # => raw value or raises
```

On timeout, `wait` returns `nil` and `wait!` raises `Dex::Timeout`. Both raise `Dex::NotAuthorized` for a denied ticket. See [Async](/operation/async) for failed jobs and store configuration.

## Exhaustive matching

If no `case/in` branch matches, Ruby raises `NoMatchingPatternError`. The result's `inspect` output identifies the operation and lists its declared error codes.

```ruby
class Order::Place < Dex::Operation
  error :out_of_stock, :payment_failed, :fraud_detected
  # ...
end
```

Handle each declared error separately when each needs a different response.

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

If you omit `:fraud_detected`, a call that returns that error raises the following exception during pattern matching.

```
#<Dex::Err(Order::Place) :fraud_detected>
  declared: [:out_of_stock, :payment_failed, :fraud_detected]
  (NoMatchingPatternError)
```

Add the missing branch, or handle the remaining codes together with a final `in Err` pattern.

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

Ruby checks the branch that runs. Exercise each error in tests to catch missing cases.
