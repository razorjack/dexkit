---
description: Dex::Func — typed computations without the side-effect machinery of Operation. Same props and errors, no transactions, callbacks, or async.
---

# Dex::Func

Computations. Same props, same error handling, same `call` convention
as Operation – but without transactions, callbacks, or async. The
minimal surface tells readers "this class computes a value."

## Basic anatomy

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

Declare typed inputs with `prop`, declare what can go wrong with
`error`, implement `perform`. The return value of `perform` is the
result.

## Calling a Func

```ruby
# Ok/Err result – pattern-match or branch on .ok?
result = Shipping::Estimate.new(cart: cart, destination: "DE").call

# Raw value – raises Dex::Error on failure
plan = Shipping::Estimate.new(cart: cart, destination: "DE").call!
```

`.call` returns `Ok` or `Err`. `.call!` returns the raw value or raises
`Dex::Error`. For one-off calls with no chaining, `.call(kwargs)` and
`.call!(kwargs)` are class-level shortcuts – same convention as Operation.

For string-keyed input (JSON payloads, queue messages, replay rows),
`call_serialized` coerces values to the declared prop types and runs
the func:

```ruby
Shipping::Estimate.call_serialized("cart" => cart_hash, "destination" => "DE")
# => Ok / Err
```

## When to use Func vs Operation

Operations do things – create records, send emails, charge cards.
Funcs compute things – calculate prices, check eligibility, estimate
shipping.

The distinction matters. When you see `Dex::Func` in a codebase, the
API surface tells you:

- No transactions, no locks, no callbacks
- No async dispatch
- No `after_commit`, no `rescue_from`
- Designed to be called from anywhere, as many times as needed

If your class has a `transaction`, `after_commit`, `before`/`after`/`around`,
or `async` – it's an Operation. If it takes inputs and returns a computed
value, it's a Func.

## What Func has

Everything you need for typed computations:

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

## What Func does not have

The whole point. Func strips away everything that implies side effects:

- No `transaction` / `after_commit`
- No `guard`
- No `before` / `after` / `around` callbacks
- No `rescue_from`
- No `async` / tickets
- No tracing
- No `explain`
- No pipeline customization (`use`)

This isn't a limitation – it's the feature.

## Properties

Same `prop` / `prop?` system as Operation, powered by Literal:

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

All type constructors work: `_Ref`, `_Nilable`, `_Array`, `_Integer`,
`_Union`. See [Properties & Types](/operation/properties) for the full
reference.

## Error handling

Declare error codes and halt with `error!`:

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

Early return with `success!`:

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

`.call` returns `Ok` or `Err`, which pattern-matches cleanly:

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

`Ok` and `Err` are available without prefix inside Func bodies. In
controllers, tests, or other classes, `include Dex::Match` first:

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

## The tandem pattern

The real power of Func shows up when paired with Operation. **Func
decides, Operation executes.** The computation is separated from the
side effects, and each class does exactly one thing.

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

The caller composes them:

```ruby
plan = Shipping::Estimate.new(
  cart: order.cart, destination: order.address.country
).call!
Shipping::Arrange.new(plan: plan, order: order).call!
```

Or pattern-match on the estimate for full control:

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

This pattern shines because:

- **Func is trivially testable** – no database, no mocks, no setup.
  Pass inputs, assert outputs
- **Func is reusable** – show the estimate in a UI preview, use it in
  a background recalculation job, feed it to an LLM tool
- **Operation stays focused** – it receives a validated plan and
  executes it. No decision logic cluttering the transaction
- **Errors surface early** – the Func catches business rule violations
  before any side effects happen

## Your app's Func base class

Funcs rarely need a shared base – they're computations with no layers, no callbacks, and no transaction machinery. But if several funcs share a context mapping or description style, the canonical home is `app/funcs/func.rb`, named just `Func`:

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

Funcs support the same `context` DSL as Operation:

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

See [Ambient Context](/operation/context) for the full reference –
resolution order, nesting, and inheritance all work the same way.

## Introspection and export

Funcs support `contract`, `to_h`, and `to_json_schema`:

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

Add `description` and `desc:` for richer metadata:

```ruby
class Shipping::Estimate < Dex::Func
  description "Estimate shipping cost and delivery time"

  prop :cart, Cart, desc: "The customer's cart"
  prop :destination, String, desc: "ISO country code"

  # ...
end
```

## Testing

Funcs are the easiest thing in your codebase to test. No database
setup, no transaction concerns, no mocking infrastructure – just
inputs and outputs.

### Setup

```ruby
# test/test_helper.rb
require "dex/func/test_helpers"

class Minitest::Test
  include Dex::Func::TestHelpers
end
```

::: tip
If you use operations, events, and funcs, `require "dex/test_helpers"` and `include Dex::TestHelpers` gives you everything in one shot. See [Installation](/guide/installation#test-setup) for details.
:::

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

Plain Minitest works fine too:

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
