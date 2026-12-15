---
description: "Help a coding agent use the installed dexkit version or give a RubyLLM chat access to selected application features."
---

# Working with AI

A coding agent editing your Rails app needs reference material. A chat assistant that looks up a customer's orders needs permission to run a query. These are separate integrations.

## Guides for coding agents

Run `bin/rails dex:guides` on the development branch to find the guides bundled with the gem. In 0.14.0 this task writes files into the app. See [LLM Guides](/tooling/llm-guides) for the version differences and a block to add to `AGENTS.md`.

For a change to checkout, for instance, point the agent to `OPERATION.md` and the existing `Order::Place` tests. The operation's declarations show which inputs are required. The tests should show which orders the application accepts and how callers handle each failure.

## Giving a chat assistant access to orders

Suppose support staff can use a chat assistant to find orders by status. A [kiosk](/tooling/kiosk) can restrict the search to the current user's orders and return just the ID and status. This example assumes `Order::Query` declares a `status` filter and your user model has an `orders` association.

```ruby
class SupportKiosk < Dex::Kiosk
  query Order::Query, as: "search_orders",
    visible: ->(user) { !user.nil? },
    params: [:status],
    scope: ->(user) { user.orders },
    serialize: ->(order) { order.slice(:id, :status) }
end

Dex.with_actor(current_user) do
  chat = RubyLLM.chat
  chat.with_tools(*Dex::Tool.for(SupportKiosk))
  chat.ask("Which orders are pending?")
end
```

The application supplies the user. The model supplies the filter. [`Dex::Tool.for`](/tool/) derives the available tools from the kiosk and checks visibility again when a tool runs. If you run calls concurrently, establish the actor in each execution context.

For a tool that changes data, declare [authorization](/operation/authorization) on the operation and select public error messages in the kiosk. Test the tool with an allowed user, a denied user and invalid input.
