---
description: "Dex::Operation.explain reports resolved inputs, permissions, guard results and pipeline settings without calling perform."
---

# Explain

Call `explain` to see which arguments Dex used and which checks passed. This is useful when the same operation behaves differently in a controller and a job.

## Basic usage

```ruby
info = Order::Place.explain(product: product, customer: customer, quantity: 2)
```

Dex builds the instance and returns a frozen hash. It skips `perform` but can load records, evaluate policies, run guards and call layer-specific `explain` methods. Those blocks can have side effects. The report can contain private prop values.

## Return shape

```ruby
Order::Place.explain(
  product: product, customer: customer, quantity: 2
)
# => {
#   operation: "Order::Place",
#
#   props: {
#     product: #<Product id=7>,
#     customer: #<Customer id=1>,
#     quantity: 2
#   },
#
#   context: {
#     resolved: { customer: #<Customer id=1> },
#     mappings: { customer: :current_customer },
#     source: { customer: :ambient }
#   },
#
#   guards: {
#     passed: true,
#     results: [
#       { name: :out_of_stock, passed: true },
#       { name: :credit_exceeded, passed: true }
#     ]
#   },
#
#   transaction: { enabled: true },
#
#   rescue_from: {
#     "Stripe::CardError" => :card_declined,
#     "Stripe::RateLimitError" => :rate_limited
#   },
#
#   callbacks: { before: 1, after: 2, around: 0 },
#
#   pipeline: [
#     :trace, :result, :guard,
#     :transaction, :rescue, :callback
#   ],
#
#   authorization: {
#     stance: :protected,
#     declarations: [{ kind: :record, prop: :customer }],
#     checks: [{ kind: :record, prop: :customer, allowed: true }],
#     authorized: true
#   },
#
#   callable: true,
#   executable: true
# }
```

## Keys

| Key | Source | Description |
|---|---|---|
| `operation` | Core | Class name |
| `description` | Core | Operation description (present only when set via `description` DSL) |
| `error` | Core | Present only when props are invalid; error message string |
| `props` | Core | Resolved and coerced property values |
| `context` | ContextSetup | Resolution details per mapped prop |
| `guards` | Layer::Guard | Per-guard pass/fail results |
| `transaction` | Layer::Transaction | Enabled flag |
| `rescue_from` | Layer::Rescue | Exception-to-code mappings |
| `callbacks` | Layer::Callback | Callback counts by type |
| `pipeline` | Core | Ordered list of active step names |
| `authorization` | Authorize | Authorization setting, declared checks and their results |
| `callable` | Core | Boolean: all guards pass |
| `executable` | Core | Permission granted and all guards pass |

## Context resolution

For each mapped prop, `context` identifies the source of the value.

```ruby
class Order::Place < Dex::Operation
  prop :product, _Ref(Product)
  prop :customer, _Ref(Customer)
  context customer: :current_customer
end

Dex.with_context(current_customer: admin) do
  info = Order::Place.explain(product: product)
  info[:context][:source][:customer]  # => :ambient
end

info = Order::Place.explain(product: product, customer: customer)
info[:context][:source][:customer]  # => :explicit
```

The possible sources are
- `:explicit` – passed as a keyword argument
- `:ambient` – filled from `Dex.context`
- `:default` – fell through to the prop's default value
- `:missing` – not provided and no default exists (partial explain only)

## Guard results

If a prerequisite failed, the dependent guard has `skipped: true`.

```ruby
info[:guards][:results]
# => [
#   { name: :missing_product, passed: false, message: "Product is required" },
#   { name: :out_of_stock, passed: false, skipped: true }
# ]
```

Failed guards include a `:message` with the reason. Skipped guards have `skipped: true` – their dependency failed, so they were never evaluated.

## Authorization section

The `authorization` section reports the [permission checks](/operation/authorization) for this call.

```ruby
info[:authorization]
# => {
#   stance: :protected,     # :undeclared | :protected | :open
#   declarations: [
#     { kind: :record, prop: :order, action: :cancel },
#     { kind: :block, name: :staff_only }
#   ],
#   checks: [
#     { kind: :record, prop: :order, allowed: true },
#     { kind: :block, name: :staff_only, allowed: false }
#   ],
#   authorized: false
# }
```

`declarations` lists the effective rules. For a valid protected operation, `checks` reports each decision. `authorized` is true for an open operation with resolved references, false for an undeclared operation, and depends on every policy check passing for a protected one.

`callable` reports guard results alone. `executable` also requires a declared authorization policy or `authorize false` and successful authorization.

## Pipeline awareness

Removing a layer changes its report. For example, after `pipeline.remove(:guard)`, Dex reports `{ passed: true, results: [] }` for guards on a valid instance. Removing the transaction layer gives `{ enabled: false }`.

## Partial explain

Missing or invalid arguments can prevent Dex from building the instance. For `Literal::TypeError` or `ArgumentError` during prop validation, the partial report includes an `error` message. Other exceptions propagate.

```ruby
info = Order::Place.explain(product: "not an id")
info[:error]      # => "Literal::TypeError: ..."
info[:props]      # => {}
info[:guards]     # => { passed: false, results: [] }
info[:callable]   # => false

info[:callbacks]  # => { before: 1, after: 2, around: 0 }
info[:pipeline]   # => [:trace, :result, :guard, ...]
```

Class-level information (transaction, rescue, callbacks, pipeline) is always available. Instance-dependent sections (props, guards) report empty or nil values. Context mappings and source tracking still work – only resolved values require a valid instance. Context source reports `:missing` for props that have no default and no ambient value.

The `error` key is absent when props are valid.

## Custom layers

Define `explain(ctx)` on a custom layer to include its settings in the report.

```ruby
class RateLimitLayer < Dex::Layer
  def explain(ctx)
    settings = ctx.operation.class.settings_for(:rate_limit)
    {
      key: settings[:key],
      max: settings[:max],
      period: settings[:period]
    }
  end
end
```

Any layer with an `explain` method that returns a non-nil value automatically appears in the explain output under its pipeline name.

## Use cases

### Console debugging

```ruby
info = Order::Place.explain(product: product, quantity: 2)
info[:guards]
# => { passed: false,
#      results: [{ name: :out_of_stock, passed: false,
#                  message: "Product must be in stock" }] }
# Aha – the product is out of stock.
```

### Admin tooling

```ruby
info = Order::Cancel.explain(order: order)

if info[:callable]
  render partial: "confirm_cancel", locals: { info: info }
else
  failed = info[:guards][:results].reject { |g| g[:passed] }
  render partial: "cannot_cancel", locals: { reasons: failed }
end
```

### LLM agent preflight

```ruby
info = Order::Place.explain(
  product: product, customer: customer, quantity: requested
)

unless info[:callable]
  failed = info[:guards][:results].reject { |g| g[:passed] }
  blockers = failed.map { |g| g[:name] }
  agent.report_infeasible(blockers)
end
```

## Checking one condition

Use a narrower method when you need only one part of the report.

```ruby
Order::Cancel.callable?(order: order)     # guards only
Order::Cancel.authorized?(order: order.id) # authorization only
Order::Cancel.executable?(order: order.id) # permissions and guards
Order::Cancel.callable(order: order)      # guards, as Ok/Err with details
```

`callable` and `callable?` check guards only. `authorized?` checks permission under the current principal. An unresolved scoped reference makes `authorized?` and `executable?` return false even for an open operation. See [Authorization](/operation/authorization) for how Dex resolves records.
