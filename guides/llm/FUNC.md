# Dex::Func — LLM Reference

Install with `rake dex:guides` or copy manually to `app/funcs/AGENTS.md`.

---

## Reference Func

All examples below build on this func unless noted otherwise:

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
Shipping::Estimate.call(cart: cart, destination: "US")           # shorthand for new(...).call
Shipping::Estimate.new(cart: cart, destination: "US").safe.call  # Ok/Err wrapper
```

Use `new(...)` form when chaining `.safe` or `.meta`.

**Func is a computation primitive.** Same props, same error handling, same `call` convention as Operation — but with a minimal 1-layer pipeline (Result only). No transactions, no callbacks, no async, no tracing. The minimal API surface signals "this class computes a value."

---

## Properties

Define typed inputs with `prop` (required) and `prop?` (optional — nilable, defaults to `nil`). Access directly as reader methods (`cart`, `destination`). Invalid values raise `Literal::TypeError`.

Reserved names: `call`, `perform`, `safe`, `meta`, `initialize`.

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
| `_Ref(Model)` | Model reference | `_Ref(User)`, `_Ref(Account, lock: true)` |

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

`_Ref(Model)` accepts model instances or IDs, coerces IDs via `Model.find(id)`. With `lock: true`, uses `SELECT FOR UPDATE`. Serializes as `{ type: "string" }` in JSON Schema.

Outside the class body (e.g., in tests), use `Dex::RefType.new(Model)` instead of `_Ref(Model)`.

---

## Error Handling

### Declaring errors

**`error(*codes)`** — restricts which codes `error!` accepts (raises `ArgumentError` on undeclared):

```ruby
error :embargoed_country, :oversized
```

Without `error` declaration, any code is accepted. Error codes inherit from parent class.

### Raising errors

**`error!(code, message = nil, details: nil)`** — halt with failure, raise `Dex::Error`:

```ruby
error!(:embargoed_country)
error!(:oversized, "Package exceeds weight limit")
error!(:invalid, "bad input", details: { field: :destination })
```

**`Dex::Error`** has `code` (Symbol), `message` (String, defaults to code.to_s), `details` (any). Pattern matching:

```ruby
begin
  Shipping::Estimate.call(cart: cart, destination: "NK")
rescue Dex::Error => e
  case e
  in { code: :embargoed_country } then handle_embargo
  in { code: :oversized, details: { weight: } } then handle_weight(weight)
  end
end
```

### Declaring success type

**`success(type)`** — validates return value (`nil` always allowed; raises `ArgumentError` on mismatch):

```ruby
success ShippingPlan   # perform must return a ShippingPlan (or nil)
```

Success type inherits from parent class.

### Early return

**`success!(value = nil, **attrs)`** — halt with success, return value immediately:

```ruby
success!(cached_plan)                # return value early
success!(cost: 0, eta: "N/A")       # kwargs become Hash
```

---

## Safe Mode (Ok/Err)

`.safe.call` wraps results instead of raising. Only catches `Dex::Error` — other exceptions propagate normally.

```ruby
result = Shipping::Estimate.new(cart: cart, destination: "US").safe.call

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
case Shipping::Estimate.new(cart: cart, destination: "US").safe.call
in Dex::Ok(cost:, eta:) then display(cost, eta)
in Dex::Err(code: :embargoed_country) then show_embargo_notice
in Dex::Err(code:, message:) then show_error(message)
end
```

**Deconstruct forms:**
- Hash: `in Dex::Ok(key:)` — destructures value's keys. `in Dex::Err(code:, message:)` — named error fields.
- Array: `in Dex::Ok[value]` — binds entire value. `in Dex::Err[error]` — binds the `Dex::Error` instance.

`Ok`/`Err` are available inside funcs without prefix (via `Dex::Match`). In other contexts, use `Dex::Ok`/`Dex::Err` or `include Dex::Match`.

**Exhaustive matching:** `case/in` raises `NoMatchingPatternError` when no branch matches. `Ok`/`Err` include rich `inspect` showing the source class, error code, message, and all declared error codes — making unhandled errors immediately actionable. Works automatically, no opt-in needed.

---

## Ambient Context

Map props to ambient context keys so they auto-fill from `Dex.with_context` when not passed explicitly. Explicit kwargs always win.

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
  Tax::Calculate.call(amount: order.subtotal)   # customer + locale auto-filled
end
```

**Resolution order:** explicit kwarg > ambient context > prop default > TypeError (if required).

**In tests** — just pass everything explicitly. No `Dex.with_context` needed:

```ruby
Tax::Calculate.call(amount: 100.0, customer: customer, locale: :en)
```

**Nesting** supported — inner blocks merge with outer, restore on exit.

**Works with optional props** (`prop?`) — if ambient context has the key, it fills in. If not, the prop is nil.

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

## What Func Does NOT Have

Func is intentionally minimal. The following Operation features are absent:

| Feature | Why absent |
|---------|-----------|
| `transaction` / `after_commit` | Not needed for computations |
| `advisory_lock` | No concurrent mutation |
| `guard` / `callable?` | No precondition system |
| `before` / `after` / `around` callbacks | No lifecycle hooks |
| `rescue_from` | No exception mapping |
| `async` / tickets | No background execution |
| Tracing (`Dex::Trace`) | No execution tracing (IDs use `fn_` prefix but no trace stack) |
| `explain` | No preflight introspection |
| `use` (pipeline customization) | Fixed 1-layer pipeline |
| `meta` | No layers read it |

`use` and `meta` raise `NoMethodError` with prescriptive messages directing you to `Dex::Operation`.

Funcs called inside an Operation's `perform` are invisible in `Dex::Trace` — they don't push trace frames. This is by design; trace the Operation, not the computation.

If you need any of these, use `Dex::Operation` instead.

---

## The Tandem Pattern

**Func decides, Operation executes.** Use Func for computation and Operation for mutation. Compose them:

```ruby
# Func: computation — no transactions, callbacks, or async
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

# Operation: mutations, transactions, the works
class Shipping::Arrange < Dex::Operation
  prop :cart, _Ref(Cart)
  prop :destination, String

  transaction true

  def perform
    plan = Shipping::Estimate.call(cart: cart, destination: destination)
    shipment = Shipment.create!(cart: cart, plan: plan)
    after_commit { ShipmentMailer.with(shipment: shipment).deliver_later }
    shipment
  end
end
```

The Func is trivially testable in isolation. The Operation orchestrates real work. Errors from the Func propagate naturally — if `Estimate` raises `Dex::Error`, `Arrange` rolls back.

---

## Testing

Funcs are trivially testable — call and assert. No test helpers needed (though you can use standard Minitest/RSpec patterns).

### Direct call

```ruby
def test_estimates_shipping
  plan = Shipping::Estimate.call(cart: cart, destination: "US")
  assert_instance_of ShippingPlan, plan
  assert_equal :ground, plan.method
end
```

### Error assertion

```ruby
def test_rejects_embargoed_country
  err = assert_raises(Dex::Error) do
    Shipping::Estimate.call(cart: cart, destination: "NK")
  end
  assert_equal :embargoed_country, err.code
end
```

### Safe mode pattern matching

```ruby
def test_safe_call_ok
  result = Shipping::Estimate.new(cart: cart, destination: "US").safe.call
  assert result.ok?
  assert_instance_of ShippingPlan, result.value
end

def test_safe_call_err
  result = Shipping::Estimate.new(cart: cart, destination: "NK").safe.call
  assert result.error?
  assert_equal :embargoed_country, result.code
end
```

### Type validation

```ruby
def test_rejects_invalid_props
  assert_raises(Literal::TypeError) do
    Shipping::Estimate.call(cart: "not a cart", destination: "US")
  end
end
```

### Contract inspection

```ruby
def test_contract
  c = Shipping::Estimate.contract
  assert_equal %i[cart destination discount_code], c.params.keys
  assert_equal ShippingPlan, c.success
  assert_equal %i[embargoed_country oversized], c.errors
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

---

**End of reference.**
