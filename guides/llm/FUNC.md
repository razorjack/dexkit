# Dex::Func

Use a function to calculate a value with typed inputs, a declared result and named errors. See the [function guide](https://dex.razorjack.net/func/).

## Estimating shipping

```ruby
class Shipping::Estimate < Dex::Func
  prop :cart, Cart
  prop :destination, String
  prop? :discount_code, String

  success ShippingPlan
  error :embargoed_country, :oversized

  description "Estimates shipping cost and delivery time"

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

**Calling:**

```ruby
Shipping::Estimate.new(cart: cart, destination: "US").call       # Ok/Err
Shipping::Estimate.new(cart: cart, destination: "US").call!      # raw value or raises Dex::Error
Shipping::Estimate.call(cart: cart, destination: "US")           # shortcut for .new(...).call
Shipping::Estimate.call!(cart: cart, destination: "US")          # shortcut for .new(...).call!
```

Use `call` to handle `Ok` or `Err`. Ignoring the result can discard a business error. Use `call!` to get the value or raise `Dex::Error`. Other exceptions propagate through both methods.

---

## App Base Class

Put common context mappings or helpers in a shared subclass when multiple calculations use them.

---

## Properties

Define typed inputs with `prop` (required) and `prop?` (optional – nilable, defaults to `nil`). Access directly as reader methods (`cart`, `destination`). Invalid values raise `Literal::TypeError`.

Reserved names: `call`, `call!`, `perform`, `meta`, `initialize`, `props_to_h`.

### Literal Types Cheatsheet

Types use `===` for validation. All constructors available in the func class body:

| Constructor | Description | Example |
|-------------|-------------|---------|
| Plain class | Matches with `===` | `String`, `Integer`, `Float`, `Hash`, `Array` |
| `_Integer(range)` | Constrained integer | `_Integer(1..)`, `_Integer(0..100)` |
| `_String(constraints)` | Constrained string | `_String(length: 1..500)` |
| `_Array(type)` | Typed array | `_Array(Integer)`, `_Array(String)` |
| `_Union(*values)` | Enum of values | `_Union("USD", "EUR", "GBP")` |
| `_Nilable(type)` | Nilable wrapper | `_Nilable(String)` |
| `_Ref(Model)` | Model reference | `_Ref(User)` |

```ruby
prop :name, String                          # any String
prop :count, Integer                        # any Integer
prop :amount, BigDecimal                    # any BigDecimal
prop :tags, _Array(String)                  # Array of Strings
prop :currency, _Union("USD", "EUR", "GBP")  # enum of values
prop :label, _Nilable(String)               # String or nil
prop :user, _Ref(User)                      # model by instance or ID
prop :title, String, default: "Untitled"    # default value
prop? :note, String                         # optional (nilable, default: nil)
prop :name, String, desc: "Full name"       # with description for export
```

`_Ref(Model)` accepts model instances or IDs, coerces IDs via `Model.find(id)` – also inside `_Nilable` and `_Array` (element-wise). `lock: true` is rejected on Func (no transaction pipeline). Serializes as `{ type: "string" }` in JSON Schema.

Outside the class body (e.g., in tests), use `Dex::RefType.new(Model)` instead of `_Ref(Model)`.

---

## Error Handling

### Declaring errors

**`error(*codes)`** – restricts which codes `error!` accepts (raises `ArgumentError` on undeclared):

```ruby
error :embargoed_country, :oversized
```

Without `error` declaration, any code is accepted. Error codes inherit from parent class. With declared codes, a `Dex::Error` escaping `perform` from a nested `call!` or a `raise` must also use a declared code; otherwise `call` and `call!` raise `ArgumentError`.

### Raising errors

**`error!(code, message = nil, details: nil)`** – halt with failure, raise `Dex::Error`:

```ruby
error!(:embargoed_country)
error!(:oversized, "Package exceeds weight limit")
error!(:invalid, "bad input", details: { field: :destination })
```

**`Dex::Error`** has `code` (Symbol), `message` (String, defaults to code.to_s), `details` (any). Pattern matching:

```ruby
begin
  Shipping::Estimate.new(cart: cart, destination: "NK").call!
rescue Dex::Error => e
  case e
  in { code: :embargoed_country } then handle_embargo
  in { code: :oversized, details: { weight: } } then handle_weight(weight)
  end
end
```

### Declaring success type

**`success(type)`** accepts a type like `prop`. Literal values such as `nil`, `false` or `123` raise at declaration. A return value outside the type raises `ArgumentError`. Declare `success _Nilable(ShippingPlan)` to allow a `nil` result.

```ruby
success ShippingPlan             # perform must return a ShippingPlan
success _Nilable(ShippingPlan)   # perform may return a ShippingPlan or nil
```

Success type inherits from parent class.

### Early return

**`success!(value = nil, **attrs)`** – halt with success, return value immediately:

```ruby
success!(cached_plan)                # return value early
success!(cost: 0, eta: "N/A")       # kwargs become Hash
```

---

## Ok/Err Results

`.call` returns `Ok` on success, `Err` on `Dex::Error`. Non-Dex exceptions propagate in both `.call` and `.call!`.

```ruby
result = Shipping::Estimate.new(cart: cart, destination: "US").call

# Ok
result.ok?     # => true
result.value   # => ShippingPlan instance
result.value!  # => ShippingPlan (or re-raises on Err)

# Err
result.error?  # => true
result.code    # => :embargoed_country
result.message # => "embargoed_country"
result.details # => nil or Hash
```

**Pattern matching:**

```ruby
case Shipping::Estimate.new(cart: cart, destination: "US").call
in Dex::Ok(cost:, eta:) then display(cost, eta)
in Dex::Err(code: :embargoed_country) then show_embargo_notice
in Dex::Err(code:, message:) then show_error(message)
end
```

**Deconstruct forms:**
- Hash: `in Dex::Ok(key:)` – destructures value's keys. `in Dex::Err(code:, message:)` – named error fields.
- Array: `in Dex::Ok[value]` – binds entire value. `in Dex::Err[error]` – binds the `Dex::Error` instance.

`Ok`/`Err` are available inside funcs without prefix (via `Dex::Match`). In other contexts, use `Dex::Ok`/`Dex::Err` or `include Dex::Match`.

**Exhaustive matching:** `case/in` raises `NoMatchingPatternError` when no branch matches. `Ok`/`Err` include rich `inspect` showing the source class, error code, message, and all declared error codes – making unhandled errors immediately actionable. Works automatically, no opt-in needed.

---

## Ambient Context

Map a prop to `Dex.context` to supply a value when the caller omits it.

```ruby
class Tax::Calculate < Dex::Func
  prop :amount, BigDecimal
  prop :locale, Symbol
  prop :customer, _Ref(Customer)

  context customer: :current_customer   # prop :customer <- Dex.context[:current_customer]
  context :locale                       # shorthand: prop :locale <- Dex.context[:locale]

  def perform
    rate = TaxRate.for(locale: locale, customer: customer)
    amount * rate
  end
end
```

**Setting context** (controller, middleware):

```ruby
Dex.with_context(current_customer: customer, locale: I18n.locale) do
  Tax::Calculate.new(amount: order.subtotal).call   # customer + locale auto-filled
end
```

**Resolution order:** explicit kwarg > ambient context > prop default > TypeError (if required).

**In tests** – just pass everything explicitly. No `Dex.with_context` needed:

```ruby
Tax::Calculate.new(amount: 100.0, customer: customer, locale: :en).call
```

**Nesting** supported – inner blocks merge with outer, restore on exit.

**Works with optional props** (`prop?`) – if ambient context has the key, it fills in. If not, the prop is nil.

**Introspection:** `MyFunc.context_mappings` returns `{ customer: :current_customer, locale: :locale }`.

**DSL validation:** `context user: :current_user` raises `ArgumentError` if no `prop :user` has been declared. Context declarations must come after the props they reference.

---

## Contract & Export

### Contract

`MyFunc.contract` returns a `Func::Contract` (frozen Data) with `params`, `success`, `errors` fields.

```ruby
c = Shipping::Estimate.contract
c.params   # => { cart: Cart, destination: String, discount_code: _Nilable(String) }
c.success  # => ShippingPlan
c.errors   # => [:embargoed_country, :oversized]
```

No `guards` field (Func has no guards).

### to_h

```ruby
Shipping::Estimate.contract.to_h
# => {
#   name: "Shipping::Estimate",
#   description: "Estimates shipping cost and delivery time",
#   params: {
#     cart: { type: "Cart", required: true },
#     destination: { type: "String", required: true },
#     discount_code: { type: "Nilable(String)", required: false }
#   },
#   success: "ShippingPlan",
#   errors: [:embargoed_country, :oversized],
#   context: { ... }   # present only if context declared
# }
```

### to_json_schema

```ruby
Shipping::Estimate.contract.to_json_schema                    # params input schema (default)
Shipping::Estimate.contract.to_json_schema(section: :success) # success return schema
Shipping::Estimate.contract.to_json_schema(section: :errors)  # error catalog schema
Shipping::Estimate.contract.to_json_schema(section: :full)    # everything
```

### Description

```ruby
class Shipping::Estimate < Dex::Func
  description "Estimates shipping cost and delivery time"

  prop :cart, Cart, desc: "The cart to ship"
  prop :destination, String, desc: "ISO country code"
end
```

Descriptions appear in `contract.to_h`, `to_json_schema`, and registry export.

### Registry Export

```ruby
Dex::Func.export                          # all funcs as hashes
Dex::Func.export(format: :json_schema)    # all as JSON Schema
```

---

## Sharing a calculation with an operation

A checkout page can preview the estimate before an operation books the shipment. Use one function for the calculation.

A function has a fixed result layer. It doesn't start a transaction, acquire locks, run callbacks or guards, register `rescue_from`, enqueue jobs, add a trace frame or support `explain`. `use` and `meta` raise `NoMethodError`. Application code can still have side effects or load model references.

```ruby

class Shipping::Estimate < Dex::Func
  prop :cart, Cart
  prop :destination, String

  success ShippingPlan
  error :embargoed_country, :oversized

  description "Estimates shipping cost and delivery time"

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
  prop :cart, _Ref(Cart)
  prop :destination, String

  transaction true

  def perform
    plan = Shipping::Estimate.new(cart: cart, destination: destination).call!
    shipment = Shipment.create!(cart: cart, plan: plan)
    after_commit { ShipmentMailer.with(shipment: shipment).deliver_later }
    shipment
  end
end
```

Test the calculation with representative inputs. Test the writes separately through the operation.

---

## Testing

### Setup

```ruby
require "dex/func/test_helpers"

class Minitest::Test
  include Dex::Func::TestHelpers
end
```

Or use `Dex::TestHelpers`, which includes the Operation, Event, Func and Webhook helpers. `testing` accepts an operation, func or webhook class and keeps one subject of each kind.

### Test Helpers

```ruby
class ShippingEstimateTest < Minitest::Test
  testing Shipping::Estimate

  def test_estimates_shipping
    result = call_func(cart: cart, destination: "US")
    assert_ok result
    assert_equal :ground, result.value.method
  end

  def test_rejects_embargoed_country
    result = call_func(cart: cart, destination: "NK")
    assert_err result, :embargoed_country
  end
end
```

`call_func` returns `Ok`/`Err`. `call_func!` returns the raw value or raises `Dex::Error`. Both accept an explicit class as first arg or use the `testing` subject.

### Direct call (without helpers)

```ruby
def test_estimates_shipping
  plan = Shipping::Estimate.new(cart: cart, destination: "US").call!
  assert_instance_of ShippingPlan, plan
end

def test_rejects_embargoed_country
  err = assert_raises(Dex::Error) do
    Shipping::Estimate.new(cart: cart, destination: "NK").call!
  end
  assert_equal :embargoed_country, err.code
end
```

---

## Registry

```ruby
Dex::Func.registry          # => #<Set: {Shipping::Estimate, Tax::Calculate, ...}>
Dex::Func.deregister(klass) # remove from registry
Dex::Func.clear!            # empty the registry
```

Only named, reachable classes are included. Anonymous classes excluded. Populates lazily via `inherited`. Separate from `Dex::Operation.registry`.
