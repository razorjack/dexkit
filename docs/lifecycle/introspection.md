---
description: Dex::Lifecycle introspection – contract, to_h, to_json_schema, and the registry for aggregate export of all lifecycles.
---

# Introspection & Export

A lifecycle's full declaration is inspectable at runtime – the same conventions as Operation, Func, Event, Form, and Query.

## Class-level readers

```ruby
Order::Lifecycle.states           # => [:draft, :pending, :confirmed, ...]
Order::Lifecycle.initial_state    # => :draft
Order::Lifecycle.transitions      # => [TransitionDef(name: :submit, ...), ...]
Order::Lifecycle.transition_names # => [:submit, :confirm, ...]
Order::Lifecycle.model_class      # => Order
Order::Lifecycle.state_column     # => :state
Order::Lifecycle.history_column   # => :transitions (or nil)
```

## Contract

```ruby
Order::Lifecycle.contract
# => #<data Dex::Lifecycle::Contract
#      states=[:draft, :pending, :confirmed, :shipped, :cancelled],
#      initial_state=:draft,
#      transitions=[...],
#      guards={submit: [:no_items]}>
```

A frozen snapshot, consistent with `Operation.contract` and `Func.contract`.

## `to_h`

```ruby
Order::Lifecycle.to_h
# => {
#   name: "Order::Lifecycle",
#   description: "Order lifecycle from creation to delivery",
#   model: "Order",
#   state_column: "state",
#   history_column: "transitions",
#   states: ["draft", "pending", "confirmed", "shipped", "cancelled"],
#   initial_state: "draft",
#   transitions: [
#     { name: "submit", from: ["draft"], to: "pending",
#       guards: ["no_items"] },
#     ...
#   ]
# }
```

## `to_json_schema`

Returns a JSON Schema (draft 2020-12) describing the lifecycle-managed fields of a record – the state column as a string enum and, when history is configured, the history column as an array of entry objects. The machine definition itself (transitions with their guards) rides along under the `lifecycle` keyword, which schema validators ignore:

```ruby
Order::Lifecycle.to_json_schema
# => {
#   "$schema": "https://json-schema.org/draft/2020-12/schema",
#   type: "object",
#   title: "Order::Lifecycle",
#   properties: {
#     "state" => { type: "string", enum: ["draft", ...],
#                  description: "Current lifecycle state. Initial: draft." },
#     "transitions" => { type: "array", items: { ... } }
#   },
#   required: ["state"],
#   lifecycle: { model: "Order", initial_state: "draft",
#                transitions: [...] }
# }
```

Useful for handing the state model to anything that speaks JSON Schema – an LLM tool definition, an API doc generator, a TypeScript codegen step.

## Registry and aggregate export

`Dex::Lifecycle` participates in the [registry](/tooling/registry): subclasses register automatically, `description` documents them, and the aggregate export walks all of them:

```ruby
Dex::Lifecycle.registry                      # => [Order::Lifecycle, ...]
Dex::Lifecycle.export(format: :hash)         # array of to_h
Dex::Lifecycle.export(format: :json_schema)  # array of to_json_schema
```
