---
description: "dexkit is an application layer for Rails. Declare operations, events, queries, forms and webhooks as Ruby classes with typed inputs."
layout: home

hero:
  name: dexkit
  text: The application layer for Rails
  tagline: "Typed operations, events, queries, forms and webhooks that work together. Declare the rules in a Ruby class, and dexkit enforces them at runtime."
  actions:
    - theme: brand
      text: Get Started
      link: /guide/introduction
    - theme: alt
      text: Installation
      link: /guide/installation
    - theme: alt
      text: View on GitHub
      link: https://github.com/razorjack/dexkit
---

## Declare it once, use it everywhere

An operation states what it accepts, what it returns and how it can fail. Controllers, views, jobs, tests and AI tools all use that one declaration.

<div class="home-split">
<div>

```ruby
class Order::Place < Dex::Operation
  prop :customer, _Ref(Customer)
  prop :product, _Ref(Product)
  prop :quantity, _Integer(1..)

  context customer: :current_customer
  success _Ref(Order)

  guard :out_of_stock, "This product is out of stock" do
    !product.in_stock?
  end

  def perform
    order = Order.create!(customer:, product:, quantity:)
    after_commit { Order::Placed.publish(order_id: order.id) }
    order
  end
end
```

</div>
<div>

::: code-group

```ruby [Controller]
# ApplicationController includes Dex::Match.
case Order::Place.call(
  customer: current_customer,
  product: params[:product_id],
  quantity: 1
)
in Ok[order]
  redirect_to order
in Err(code: :out_of_stock, message:)
  redirect_to products_path, alert: message
end
```

```erb [View]
<%# Check the guards without placing the order. %>
<% check = Order::Place.callable(
     customer: @customer, product: @product, quantity: 1
   ) %>

<%= button_to "Buy now", orders_path,
      disabled: !check.ok?,
      title: check.error&.message %>
```

```ruby [Job]
# Run the same operation through Active Job.
# _Ref props accept a record or its ID.
# The job stores the ID and the worker loads the record.
Order::Place.new(
  customer: current_customer,
  product: 42,
  quantity: 1
).async(queue: :low).call
```

```ruby [Test]
class PlaceOrderTest < Minitest::Test
  include Dex::Operation::TestHelpers
  testing Order::Place

  def test_rejects_a_sold_out_product
    result = call_operation(
      customer: customer, product: sold_out, quantity: 1
    )

    assert_err result, :out_of_stock
  end
end
```

```ruby [AI tool]
# Order::Place also needs an `authorize` rule here.
Dex.with_actor(current_user) do
  Dex.with_context(current_customer: current_customer) do
    tool = Dex::Tool.from(Order::Place,
      visible: true,
      params: %i[product quantity],
      unscoped_refs: :allow,
      serialize: ->(order) { order.slice(:id) },
      errors: :all)

    chat = RubyLLM.chat.with_tools(tool)
    chat.ask("Order two of product 7")
  end
end
```

```ruby [JSON Schema]
Order::Place.contract.to_json_schema
# => {
#   title: "Order::Place",
#   type: "object",
#   properties: {
#     "customer" => { type: "string", description: "Customer ID" },
#     "product" => { type: "string", description: "Product ID" },
#     "quantity" => { type: "integer", minimum: 1 }
#   },
#   required: ["customer", "product", "quantity"],
#   ...
# }
```

:::

</div>
</div>

`_Ref` accepts a record or its ID. `context` fills in the customer when the caller leaves it out, so the AI tool never asks the model for one. With Active Record, `perform` runs in a transaction. On Rails 7.2 or newer, the event goes out only after the order is committed.

## Follow the work across your app

Operations and event handlers record who started the work and what called what. When work moves to a background job, dexkit sends the trace along.

```text
user:42 > Order::Place(op_1pECdK5) > [Order::Placed] ReserveShipment(hd_1pECdK5) > Shipment::Reserve(op_1pECdK5)
```

You can write this line to your logs or an audit table. [Read about tracing](/operation/tracing).

## Pick the class for the task

Start with one class and add others when you need them. They follow the same conventions, so much of what you learn in one applies to the others.

<div class="home-grid">
<div>

### Do the work

- **[Dex::Operation](/operation/)** runs a business action in a transaction and reports expected errors by name.
- **[Dex::Func](/func/)** calculates a price or checks eligibility with typed inputs and a return value.

</div>
<div>

### React to changes

- **[Dex::Event](/event/)** publishes a fact once. Each subscriber runs inline or in a job.
- **[Dex::Webhook](/webhook/)** verifies provider requests, recognizes duplicates and extracts typed fields. Not released yet; available on `master`.

</div>
<div>

### Handle user input

- **[Dex::Form](/form/)** validates fields from several models in one form and shows errors beside each field.
- **[Dex::Query](/query/)** defines the filters and sort orders for a search page or API.

</div>
<div>

### Open your app to agents and APIs

- **[Dex::Kiosk](/tooling/kiosk)** chooses which operations and queries a caller can see and which data they receive.
- **[Dex::Tool](/tool/)** turns the items in a kiosk into tools for a RubyLLM chat.

</div>
</div>

## Give an AI agent limited access

A kiosk lists what an outside caller may do. With this one, an agent can search the current user's orders and cancel one that hasn't shipped.

<div class="home-split">
<div>

```ruby
class Order::Cancel < Dex::Operation
  prop :order, _Ref(Order, scope: :authorized)
  authorize :order

  success _Ref(Order)
  error :already_shipped,
    "This order has already shipped"

  def perform
    error!(:already_shipped) if order.shipped?

    order.update!(status: "cancelled")
    order
  end
end
```

</div>
<div>

```ruby
class SupportKiosk < Dex::Kiosk
  query Order::Query, as: "search_orders",
    visible: ->(user) { !user.nil? },
    params: [:status],
    scope: ->(user) { user.orders },
    serialize: ->(order) { order.slice(:id, :status) }

  operation Order::Cancel, as: "cancel_order",
    visible: ->(user) { !user.nil? },
    params: [:order],
    serialize: ->(order) { order.slice(:id, :status) },
    errors: :all
end
```

</div>
</div>

```ruby
Dex.with_actor(current_user) do
  chat = RubyLLM.chat
  chat.with_tools(*Dex::Tool.for(SupportKiosk))
  chat.ask("Cancel my pending order")
end
```

`Order::Cancel` gets its [authorization](/operation/authorization) rules from your Pundit or Action Policy classes. If the model asks for someone else's order, it gets `not_authorized`. If the order has shipped, it gets the message declared on the operation. The same kiosk can back an HTTP API or an MCP server.

## Fits the Rails app you have

```bash
bundle add dexkit
```

- **Database:** Active Record and Mongoid. dexkit manages transactions with Active Record.
- **Background jobs:** any Active Job backend.
- **Permissions:** adapters for Pundit and Action Policy, or your own rules.
- **Tests:** Minitest helpers for operations, functions, events and webhooks.
- **Coding agents:** the gem includes a [guide for each pattern](/tooling/llm-guides) that matches the installed version. This site publishes [llms.txt](https://dex.razorjack.net/llms.txt).

dexkit requires Ruby 3.2 or newer. Minor releases may include breaking changes until 1.0. Read the [introduction](/guide/introduction) for a tour, or the [design philosophy](/guide/philosophy) for the reasoning behind it.
