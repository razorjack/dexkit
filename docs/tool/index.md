---
description: Dex::Tool – render a Dex::Kiosk's visible items as RubyLLM tools; execution dispatches through the kiosk under the ambient principal.
---

# Tool

`Dex::Tool` renders a [kiosk](/tooling/kiosk) as LLM-callable tools via [ruby-llm](https://github.com/crmne/ruby-llm). The kiosk owns the exposure – which items are visible to whom, which params cross, how results serialize, which error messages are public. `Dex::Tool` is a thin renderer over it: no schemas of its own, no security of its own.

```ruby
class Order::Kiosk < Dex::Kiosk
  description "Order tools for the shopping agent"

  operation Order::Place, as: "place_order", visible: true,
    params: :all, serialize: :value,
    errors: { out_of_stock: "The product is out of stock" }

  query Product::Query, as: "search_products", visible: true,
    params: :all, scope: -> { Product.active },
    serialize: ->(r) { r.as_json(only: %i[id name price stock]) }

  explain true
end

Dex.with_actor(current_user) do
  chat = RubyLLM.chat(model: "gpt-5-mini")
  chat.with_tools(*Dex::Tool.for(Order::Kiosk))
  chat.ask("Order 2 units of Wireless Headphones")
end
```

The LLM sees three tools – `search_products`, `place_order`, and `explain` – with names, parameter schemas, descriptions, and public error codes all taken from the kiosk's manifest. Item declaration rules (projections, visibility, authorization stances) live on the [kiosk page](/tooling/kiosk); this page covers rendering and execution.

## Setup

Add `ruby-llm` to your Gemfile:

```ruby
gem "ruby_llm"
```

`Dex::Tool` is lazy-loaded – it only requires `ruby-llm` when you call it. If the gem isn't installed, you get a clear `LoadError`.

## Rendering: Tool.for

`Dex::Tool.for(kiosk)` renders the kiosk's visible items – including the explain item when `explain true` is set – as one `RubyLLM::Tool` instance per item:

- **name** – the item's external name (`"place_order"`)
- **description** – the item's description plus the projected error codes and messages
- **params_schema** – the JSON Schema derived from the item's `params:` projection

Visibility is a per-principal answer, so the rendered set depends on who is ambient. Render inside `Dex.with_actor`, and re-render when switching actors:

```ruby
public_tools = Dex::Tool.for(Order::Kiosk)
staff_tools = Dex.with_actor(staff) { Dex::Tool.for(Order::Kiosk) }
```

Rendering captures nothing: no principal, no scope, no authorization result. It is a snapshot of what the current actor could see – execution re-checks everything.

## Execution

A tool's `execute` calls `kiosk.call(name, params:)` under whatever principal is ambient *at execution time*:

- `Ok` → the projected, [Wire::Strict](/tooling/wire-strict)-scrubbed value
- `Err` → `{ "error" => code, "message" => message, "details" => ... }` (details only when the projection declares them)

Every outcome is structured. Unknown items, invalid params, denials, and crashes come back as the kiosk's reserved codes – `unknown_item`, `invalid_params`, `not_authorized`, `dispatch_failed` – so the LLM always gets something it can reason about instead of an exception.

Because nothing is captured at render, a tool rendered under one actor and executed under another follows the execution-time principal: an item that actor can't see converges on `unknown_item`, a protected item they can see but not run returns `not_authorized`. Rendering is a menu, not a grant.

## One-off tools: Tool.from

`Dex::Tool.from(klass, **projection)` builds a single-item anonymous kiosk – never registered – around one operation or query, and renders it:

```ruby
tool = Dex::Tool.from(Order::Place,
  visible: true, params: :all, serialize: :value,
  errors: { out_of_stock: "The product is out of stock" })

Dex::Tool.from(Product::Query,
  visible: true, params: :all,
  scope: -> { Product.active },
  serialize: ->(r) { r.as_json(only: %i[id name price]) })
```

It takes the full item projection – `visible:`, `params:`, `serialize:`, `errors:` for operations; `scope:` and friends for queries – and runs the same declaration-time validation as a named kiosk. There are no shortcuts: omitting `visible:`, exposing an operation without an authorization stance, or projecting an unscoped `_Ref` prop all raise `ArgumentError` at build time.

The tool name derives from the class name (`Order::Place` → `"order_place"`); pass `as:` to override.

`Tool.from` renders for the current principal, just like `Tool.for`. When `visible:` hides the item from that principal it returns `nil` – no name, description, or schema is rendered – so `compact` the result when visibility is conditional:

```ruby
tools = Dex.with_actor(current_user) do
  [
    Dex::Tool.from(Order::Place, visible: true, **place_projection),
    Dex::Tool.from(Order::Refund, visible: :authorized, **refund_projection)
  ].compact
end
```

`Tool.from` is for a quick single tool. The moment you have two, declare a kiosk – one place to read what your agent can do.

## Security model

The tools inherit the kiosk's guarantees wholesale:

| Layer | Mechanism | What it guarantees |
|---|---|---|
| Stance | every exposed operation declares `authorize` checks or `authorize false` | nothing renders without an explicit authorization decision |
| Visibility | `visible:` evaluated per-principal at render, re-checked at execution | invisible items are indistinguishable from unknown ones |
| Projection | `params:`, `serialize:`, `errors:`, query `scope:` – explicit, validated at declaration | only projected inputs, outputs, and error messages cross the boundary |
| Scrubbing | every outgoing value passes `Dex::Wire::Strict`; failures collapse into reserved codes | no models, runtime error messages, or internals leak to the LLM |

The renderer adds nothing and can bypass nothing – whatever the LLM sends, enforcement happens in kiosk dispatch.

## Concurrency

Identity is fiber-local. RubyLLM's default sequential tool execution runs inside your `Dex.with_actor` block and inherits it – the common case just works.

Concurrent tool execution is different: threads or fibers created outside a `with_actor` do not inherit fiber-locals. Each concurrent execution context must install `Dex.with_actor` (and any `Dex.with_context`) itself, or calls fail closed as unauthenticated:

```ruby
Thread.new { tool.execute }.value
# fails closed – no ambient identity in the new thread

Thread.new do
  Dex.with_actor(current_user) { tool.execute }
end.value
# works
```

Failing closed is deliberate: an executor pool must never silently borrow another request's identity.

## What happened to Tool.all and from_namespace

`Dex::Tool.all`, `Dex::Tool.from_namespace`, and the global explain tool are gone. Registry-wide rendering exposed whatever happened to be loaded; exposure is now a declaration. Declare a kiosk, expose exactly the items you mean to, and turn on `explain true` for preflight – everything the old helpers did implicitly, the kiosk does explicitly, with validation.
