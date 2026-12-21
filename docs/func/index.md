---
description: "Dex::Func wraps a calculation in a Ruby class with typed inputs, a return type and named errors. Use the same calculation in a preview and an operation."
---

# Dex::Func

Use `Dex::Func` for a calculation that several callers need. Declare its inputs with `prop`, name the errors callers can handle and return the computed value from `perform`.

## Defining a function

```ruby
class Shipping::Estimate < Dex::Func
  prop :cart, Cart
  prop :destination, String

  error :embargoed_country
  error :oversized

  def perform
    error!(:embargoed_country) if restricted?(destination)
    error!(:oversized) if cart.total_weight > MAX_WEIGHT

    ShippingPlan.new(
      method: select_method,
      cost: calculate_cost,
      eta: estimate_delivery
    )
  end
end
```

## Calling a Func

```ruby
# Ok/Err result – pattern-match or branch on .ok?
result = Shipping::Estimate.new(cart: cart, destination: "DE").call

# Raw value – raises Dex::Error on failure
plan = Shipping::Estimate.new(cart: cart, destination: "DE").call!
```

`call` returns `Ok` or `Err`. `call!` returns the value or raises `Dex::Error` for a business error. Both are available on the class and on instances. Unexpected exceptions propagate in either case.

For a JSON payload or a queue message, `call_serialized` converts input to the declared prop types before calling the function.

```ruby
Shipping::Estimate.call_serialized("cart" => cart_hash, "destination" => "DE")
# => Ok / Err
```

## Function API

| Feature | Example |
|---|---|
| `prop` / `prop?` | Typed properties via Literal |
| `error :code` | Declared error codes |
| `success Type` | Declared return type |
| `error!(code, message, details:)` | Fail with business error |
| `success!(value)` | Early return |
| `new(...).call` / `.call` | Returns `Ok` / `Err` |
| `new(...).call!` / `.call!` | Returns raw value or raises |
| `context` | Ambient context injection |
| `description` | Human-readable description |
| `contract` / `to_h` / `to_json_schema` | Introspection and export |

Use an [operation](/operation/) when the work needs guards, callbacks, a transaction, `rescue_from`, tracing or async execution. A function has a fixed result layer. It rejects `use` and `meta`. Ruby still allows side effects in `perform`.

## Properties

Declare required inputs with `prop` and optional inputs with `prop?`.

```ruby
class Order::PriceBreakdown < Dex::Func
  prop :line_items, _Array(LineItem)
  prop :currency, _Union("USD", "EUR", "GBP")
  prop? :coupon_code, String

  def perform
    subtotal = line_items.sum(&:price)
    discount = apply_coupon(subtotal, coupon_code)
    tax = calculate_tax(subtotal - discount, currency)

    { subtotal:, discount:, tax:,
      total: subtotal - discount + tax }
  end
end
```

See [Properties and types](/operation/properties) for `_Ref`, `_Nilable`, `_Array`, `_Integer` and `_Union`.

## Error handling

Use `error!` to stop the calculation with a declared error.

```ruby
class Leave::Balance < Dex::Func
  prop :employee, _Ref(Employee)
  prop :year, Integer

  error :no_leave_policy
  error :year_out_of_range

  def perform
    policy = employee.leave_policy
    error!(:no_leave_policy) unless policy

    unless (2020..Date.today.year).cover?(year)
      error!(:year_out_of_range,
        "Year must be between 2020 and #{Date.today.year}")
    end

    {
      total: policy.days_per_year,
      used: employee.leave_days_used(year),
      remaining: policy.days_per_year -
        employee.leave_days_used(year)
    }
  end
end
```

Once a func declares errors, a `Dex::Error` from a nested `call!` must use a declared code too. An undeclared one raises `ArgumentError`, the same as `error!` with an undeclared code. See [errors from nested operations](/operation/errors#errors-from-nested-operations).

Use `success!` to return a value early.

```ruby
class Employee::EligibilityCheck < Dex::Func
  prop :employee, _Ref(Employee)
  prop :benefit, Symbol

  def perform
    success!(eligible: false, reason: "Probation period") if employee.probationary?

    {
      eligible: meets_criteria?(employee, benefit),
      reason: nil
    }
  end
end
```

## Pattern matching

Match the result of `call` with `Ok` and `Err`. Outside a function or operation, include `Dex::Match` first.

```ruby
case Shipping::Estimate.new(cart: cart, destination: "IR").call
in Ok(cost:, eta:)
  render_estimate(cost, eta)
in Err(code: :embargoed_country)
  render_embargo_notice
in Err(code: :oversized)
  render_oversized_warning
end
```

In a controller, match each error that needs a different response.

```ruby
class ShippingController < ApplicationController
  include Dex::Match

  def estimate
    case Shipping::Estimate.new(
      cart: current_cart,
      destination: params[:country]
    ).call
    in Ok[plan]
      render json: plan
    in Err(code:, message:)
      render json: { error: code, message: }, status: 422
    end
  end
end
```

## Using a function in an operation

A checkout page can show a shipping estimate before the customer places the order. The booking operation accepts the same `ShippingPlan` that the page displays.

```ruby
class Shipping::Estimate < Dex::Func
  prop :cart, Cart
  prop :destination, String

  error :embargoed_country
  error :oversized

  def perform
    error!(:embargoed_country) if restricted?(destination)
    error!(:oversized) if cart.total_weight > MAX_WEIGHT

    ShippingPlan.new(
      method: select_method,
      cost: calculate_cost,
      eta: estimate_delivery
    )
  end
end

class Shipping::Arrange < Dex::Operation
  prop :plan, ShippingPlan
  prop :order, Order

  transaction true

  def perform
    shipment = Shipment.create!(
      plan.to_attributes.merge(order:)
    )
    ShippingProvider.book!(shipment)
    shipment
  end
end
```

If an invalid destination should stop the caller, use `call!`.

```ruby
plan = Shipping::Estimate.new(
  cart: order.cart, destination: order.address.country
).call!
Shipping::Arrange.new(plan: plan, order: order).call!
```

To offer another shipping method, match the error code from `call`.

```ruby
include Dex::Match

case Shipping::Estimate.new(
  cart: order.cart,
  destination: order.address.country
).call
in Ok[plan]
  Shipping::Arrange.new(plan: plan, order: order).call!
in Err(code: :embargoed_country)
  notify_customer_embargo(order)
in Err(code: :oversized)
  escalate_to_freight_team(order)
end
```

## Your app's Func base class

Use a shared base if several functions need the same context mappings or helpers.

```ruby
# app/funcs/func.rb
class Func < Dex::Func
  context :locale
end

# app/funcs/shipping/estimate.rb
class Shipping::Estimate < Func
  # ...
end
```

## Context

The `context` declaration supplies inputs from the current context.

```ruby
class Order::PriceBreakdown < Dex::Func
  prop :line_items, _Array(LineItem)
  prop :currency, Symbol

  context :currency

  def perform
    # currency auto-filled from Dex.context[:currency]
    calculate_breakdown(line_items, currency)
  end
end
```

```ruby
Dex.with_context(currency: :usd) do
  Order::PriceBreakdown.new(line_items: items).call
end
```

See [Ambient context](/operation/context) for resolution order, nesting and inheritance.

## Introspection and export

Inspect the function's inputs, errors and return type with `contract` or export the declarations.

```ruby
Shipping::Estimate.contract
# => #<data Dex::Func::Contract
#      params={cart: Cart, destination: String},
#      success=nil,
#      errors=[:embargoed_country, :oversized]>

Shipping::Estimate.contract.to_h
# => { name: "Shipping::Estimate", params: { ... }, errors: [...] }

Shipping::Estimate.contract.to_json_schema
# => JSON Schema (Draft 2020-12)
```

Add `description` and `desc:` to include documentation in the export.

```ruby
class Shipping::Estimate < Dex::Func
  description "Estimate shipping cost and delivery time"

  prop :cart, Cart, desc: "The customer's cart"
  prop :destination, String, desc: "ISO country code"

  # ...
end
```

## Testing

For a calculation that uses only its arguments, pass the inputs and assert on the result.

### Setup

```ruby
# test/test_helper.rb
require "dex/func/test_helpers"

class Minitest::Test
  include Dex::Func::TestHelpers
end
```

Use `require "dex/test_helpers"` and `include Dex::TestHelpers` for the combined helpers.

### With test helpers

`call_func` returns `Ok` / `Err`. `call_func!` returns the raw value or raises `Dex::Error`. Both accept an explicit class as first argument or use the `testing` subject.

```ruby
class ShippingEstimateTest < Minitest::Test
  testing Shipping::Estimate

  def test_calculates_shipping
    result = call_func(
      cart: build_cart(weight: 5),
      destination: "DE"
    )

    assert_ok result
    assert_equal :standard, result.value.method
  end

  def test_rejects_embargoed_country
    result = call_func(
      cart: build_cart(weight: 1),
      destination: "IR"
    )

    assert_err result, :embargoed_country
  end

  def test_bang_returns_raw_value
    plan = call_func!(
      cart: build_cart(weight: 5),
      destination: "DE"
    )

    assert_equal :standard, plan.method
  end
end
```

### Without test helpers

You can also call the function directly in Minitest.

```ruby
class ShippingEstimateTest < Minitest::Test
  def test_calculates_shipping
    plan = Shipping::Estimate.new(
      cart: build_cart(weight: 5),
      destination: "DE"
    ).call!

    assert_equal :standard, plan.method
  end

  def test_rejects_embargoed_country
    error = assert_raises(Dex::Error) do
      Shipping::Estimate.new(
        cart: build_cart(weight: 1),
        destination: "IR"
      ).call!
    end

    assert_equal :embargoed_country, error.code
  end
end
```
