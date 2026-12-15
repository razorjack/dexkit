---
description: "Dex registries list loaded classes. Inspect an individual declaration or export registered classes as hashes and JSON Schema."
---

# Registry & Export

Use a registry to find the classes loaded in this process. Export their declarations to build documentation or inspect the inputs and results that a class supports.

## Description

Use `description` to explain the action or event to callers.

```ruby
class Order::Place < Dex::Operation
  description "Place a new order for a customer"

  prop :customer, _Ref(Customer)
  prop :product, _Ref(Product)
  prop :quantity, _Integer(1..)

  def perform
    # ...
  end
end
```

Descriptions are inherited – a child class without its own description uses the parent's.

### Property descriptions

Add `desc:` to document an argument.

```ruby
class Order::Place < Dex::Operation
  description "Place a new order for a customer"

  prop :customer, _Ref(Customer), desc: "The customer placing the order"
  prop :product, _Ref(Product), desc: "Product to order"
  prop :quantity, _Integer(1..), desc: "Number of units (minimum 1)"
  prop? :note, String, desc: "Optional note for the warehouse"

  def perform
    # ...
  end
end
```

`desc:` works on both `prop` and `prop?`, on Operations and Events alike. Descriptions appear in `contract.to_h`, JSON Schema output, and LLM tool definitions.

## Registry

Each pattern has its own registry. Dex adds named subclasses when they load.

```ruby
Dex::Operation.registry
# => #<Set: {Order::Place, Order::Cancel, Employee::Onboard, ...}>

Dex::Event.registry
# => #<Set: {Order::Placed, Order::Cancelled, ...}>

Dex::Event::Handler.registry
# => #<Set: {NotifyWarehouse, SendConfirmation, ...}>

Dex::Webhook.registry
# => #<Set: {Stripe::ChargeSucceeded, Stripe::ChargeRefunded, ...}>
```

`Dex::Webhook.registry` lists **concrete webhook classes only** – dispatchers and `abstract` bases are excluded by explicit role filtering. See [Webhook contracts](/webhook/contracts).

Each call returns a frozen Set. Anonymous classes (created with `Class.new`) are excluded. Stale classes that are no longer reachable after code reload are also filtered out automatically.

### Deregistering

You can remove a class during test cleanup.

```ruby
Dex::Operation.deregister(Order::LegacyPlace)
```

Clear the whole registry with `clear!`.

```ruby
Dex::Operation.clear!
```

### Zeitwerk compatibility

Rails autoloads classes as needed. Eager load the application before reading a registry if you need a complete list. Dex excludes stale class objects after a reload.

```ruby
Rails.application.eager_load!
Dex::Operation.registry  # now contains everything
```

The `dex:export` rake task does this automatically.

## Exporting contracts

### Single operation

Use `contract.to_h` to inspect an operation's exported declarations.

```ruby
Order::Place.contract.to_h
# => {
#   name: "Order::Place",
#   description: "Place a new order for a customer",
#   params: {
#     customer: {
#       type: "Ref(Customer)", required: true,
#       desc: "The customer placing the order"
#     },
#     product: {
#       type: "Ref(Product)", required: true,
#       desc: "Product to order"
#     },
#     quantity: {
#       type: "Integer(1..)", required: true,
#       desc: "Number of units (minimum 1)"
#     },
#     note: {
#       type: "Nilable(String)", required: false,
#       desc: "Optional note for the warehouse"
#     }
#   },
#   success: "Ref(Order)",
#   errors: [:out_of_stock],
#   guards: [
#     { name: :product_available,
#       message: "Product must be in stock" }
#   ],
#   context: { customer: :current_customer },
#   pipeline: [
#     :trace, :result, :guard,
#     :transaction, :rescue, :callback
#   ],
#   settings: {
#     transaction: { enabled: true }
#   }
# }
```

### JSON Schema

Choose which part of the operation to describe with JSON Schema (Draft 2020-12).

```ruby
Order::Place.contract.to_json_schema(section: :params)
# => {
#   "$schema": "https://json-schema.org/draft/2020-12/schema",
#   type: "object",
#   title: "Order::Place",
#   description: "Place a new order for a customer",
#   properties: {
#     "customer" => {
#       type: "string", description: "Customer ID"
#     },
#     "product" => {
#       type: "string", description: "Product ID"
#     },
#     "quantity" => {
#       type: "integer", minimum: 1,
#       description: "Number of units (minimum 1)"
#     },
#     "note" => {
#       oneOf: [{ type: "string" }, { type: "null" }],
#       description: "Optional note..."
#     }
#   },
#   required: ["customer", "product", "quantity"],
#   additionalProperties: false
# }
```

The following sections are available.

| Section | What it describes |
|---|---|
| `:params` | Input parameters (default) |
| `:success` | Success return type |
| `:errors` | Error code schemas |
| `:full` | All three combined |

### Type serialization

`to_h` describes types as strings. `to_json_schema` uses JSON Schema types.

| Ruby type | String | JSON Schema |
|---|---|---|
| `String` | `"String"` | `{ type: "string" }` |
| `Integer` | `"Integer"` | `{ type: "integer" }` |
| `_Integer(1..)` | `"Integer(1..)"` | `{ type: "integer", minimum: 1 }` |
| `_Ref(Order)` | `"Ref(Order)"` | `{ type: "string", description: "Order ID" }` |
| `_Nilable(String)` | `"Nilable(String)"` | `{ oneOf: [{ type: "string" }, { type: "null" }] }` |
| `_Array(String)` | `"Array(String)"` | `{ type: "array", items: { type: "string" } }` |
| `_Union("USD", "EUR")` | `"Union(\"USD\", \"EUR\")"` | `{ enum: ["USD", "EUR"] }` |
| `BigDecimal` | `"BigDecimal"` | `{ type: "string", pattern: "..." }` |

### Events

Event classes provide `to_h` and `to_json_schema` directly.

```ruby
Order::Placed.to_h
# => {
#   name: "Order::Placed",
#   description: "Fired when an order is successfully placed",
#   props: {
#     order_id: { type: "Integer", required: true },
#     total:    { type: "BigDecimal", required: true }
#   }
# }

Order::Placed.to_json_schema
# => { "$schema": "...", type: "object", title: "Order::Placed", ... }
```

### Handlers

```ruby
NotifyWarehouse.to_h
# => {
#   name: "NotifyWarehouse",
#   events: ["Order::Placed"],
#   retries: 3,
#   transaction: false,
#   pipeline: [:transaction, :callback]
# }
```

## Bulk export

Call `export` to include all registered classes.

```ruby
Dex::Operation.export(format: :hash)
# => [{ name: "Employee::Onboard", ... }, { name: "Order::Place", ... }, ...]

Dex::Operation.export(format: :json_schema, section: :params)
# => [{ "$schema": "...", title: "Employee::Onboard", ... }, ...]

Dex::Event.export(format: :hash)
# => [{ name: "Order::Placed", ... }, ...]

Dex::Event::Handler.export(format: :hash)
# => [{ name: "NotifyWarehouse", ... }, ...]

Dex::Webhook.export(format: :hash)
# => [{ name: "Stripe::ChargeSucceeded", source: :stripe, ... }, ...]

Dex::Webhook.export(format: :json_schema)
# => [{ "$schema": "...", title: "Stripe::ChargeSucceeded", ... }, ...]
```

Results are sorted by class name. Webhook exports carry each prop's payload path – `at:` in the hash form, `x-dex-at` in JSON Schema. See [Webhook Contracts & Export](/webhook/contracts) for the full shape.

## Rake task

The Rails integration provides `dex:export`.

```bash
# Export all operations as hash (default)
rake dex:export

# Export as JSON Schema
rake dex:export FORMAT=json_schema

# Export events
rake dex:export SECTION=events

# Export handlers
rake dex:export SECTION=handlers

# Export webhooks – every external event the app consumes
rake dex:export SECTION=webhooks

# Write to file
rake dex:export FILE=tmp/operations.json
```

| Env var | Values | Default |
|---|---|---|
| `FORMAT` | `hash`, `json_schema` | `hash` |
| `SECTION` | `operations`, `funcs`, `events`, `handlers`, `webhooks` | `operations` |
| `FILE` | File path | stdout |

The task calls `Rails.application.eager_load!` before exporting, so all classes are registered regardless of autoloading state.
