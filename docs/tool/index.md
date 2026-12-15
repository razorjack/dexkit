---
description: "Dex::Tool creates RubyLLM tools from the kiosk items visible to the current user. Each execution checks permissions again."
---

# Dex::Tool

Use `Dex::Tool` to give a [RubyLLM](https://github.com/crmne/ruby-llm) chat access to selected operations and queries. A [kiosk](/tooling/kiosk) defines the names, arguments, permissions and public responses.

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

If all three items are visible, the chat can search products, place an order and check whether a call would be allowed.

## Setup

Add the RubyLLM gem to your Gemfile.

```ruby
gem "ruby_llm"
```

Dex loads RubyLLM the first time you use `Dex::Tool`. A missing dependency raises `LoadError`.

## Listing tools with Tool.for

`Dex::Tool.for(kiosk)` returns one `RubyLLM::Tool` per visible item, including `explain` when enabled. Each tool has these attributes.

- **name** – the item's external name (`"place_order"`)
- **description** – the item's description plus the projected error codes and messages
- **params_schema** – JSON Schema for the allowed arguments

Build the list inside `Dex.with_actor` and rebuild it when the user changes.

```ruby
public_tools = Dex::Tool.for(Order::Kiosk)
staff_tools = Dex.with_actor(staff) { Dex::Tool.for(Order::Kiosk) }
```

The list describes what that user can see at that moment. Tools don't save the principal, scope or permission decision.

## Execution

`execute` calls `kiosk.call(name, params:)` using the principal in the current fiber.

- `Ok` returns the serialized value after [strict validation](/tooling/wire-strict).
- `Err` → `{ "error" => code, "message" => message, "details" => ... }` (details only when the projection declares them)

If access changes after the chat starts, an item that is now hidden returns `unknown_item`. A visible operation that the current principal cannot run returns `not_authorized`. Invalid arguments return `invalid_params` and internal dispatch failures return `dispatch_failed`.

## Creating one tool with Tool.from

`Dex::Tool.from` builds an anonymous kiosk with one item.

```ruby
tool = Dex::Tool.from(Order::Place,
  visible: true, params: :all, serialize: :value,
  errors: { out_of_stock: "The product is out of stock" })

Dex::Tool.from(Product::Query,
  visible: true, params: :all,
  scope: -> { Product.active },
  serialize: ->(r) { r.as_json(only: %i[id name price]) })
```

The same [item options](/tooling/kiosk) apply. Declare visibility, allowed arguments and serialization. An operation needs explicit authorization settings and public errors. A query needs a scope. By default, Dex rejects unscoped model references.

By default `Order::Place` becomes `"order_place"`. Override the name with `as:`.

If the current principal cannot see the item, `Tool.from` returns `nil`. Use `compact` to remove hidden items.

```ruby
tools = Dex.with_actor(current_user) do
  [
    Dex::Tool.from(Order::Place, visible: true, **place_projection),
    Dex::Tool.from(Order::Refund, visible: :authorized, **refund_projection)
  ].compact
end
```

A named kiosk makes it easier to share a set of tools across chats.

## Concurrency

Calls in the same fiber as `Dex.with_actor` use its principal. If your executor starts threads or fibers, set `Dex.with_actor` and any required `Dex.with_context` values inside each one.

```ruby
Thread.new { tool.execute }.value
# fails closed – no ambient identity in the new thread

Thread.new do
  Dex.with_actor(current_user) { tool.execute }
end.value
# works
```

Without a principal, the policy receives `nil`. Check how your application handles anonymous calls.

## Migrating older tool lists

Replace `Dex::Tool.all` and `Dex::Tool.from_namespace` with `Dex::Tool.for(YourKiosk)`. Declare the items on that kiosk and add `explain true` if you used the global explain tool.
