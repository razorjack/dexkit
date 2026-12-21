---
description: "An overview of dexkit's building blocks – operations, functions, events, queries, forms, webhooks, kiosks and tools – and how they work together in a Rails app."
---

# Introduction

dexkit is an application layer for Rails. It has eight base classes for the code between your controllers and models, and you can use each one independently. You declare inputs and results in Ruby, and dexkit checks them at runtime. Equip to gain +4 DEX.

- **[Dex::Operation](/operation/)** – service objects with typed props, structured errors, transactions, and async execution
- **[Dex::Func](/func/)** – calculations with the same typed inputs and errors as operations, without transactions, callbacks or background jobs
- **[Dex::Event](/event/)** – frozen domain events with inline or async subscribers and a record of what caused each event
- **[Dex::Query](/query/)** – declarative filters and sorts for Active Record and Mongoid scopes
- **[Dex::Form](/form/)** – form objects with typed fields, nested forms, and Rails form builder compatibility
- **[Dex::Webhook](/webhook/)** – verify incoming requests, detect duplicate deliveries and extract typed fields from the payload
- **[Dex::Kiosk](/tooling/kiosk)** – choose which operations and queries a caller can see and which data they receive
- **[Dex::Tool](/tool/)** – make the operations and queries in a kiosk available to a RubyLLM chat

An AI agent, an MCP server and a public API can all use the same kiosk. Operations check [authorization](/operation/authorization) when they run.

The [integration guide](/tooling/integration) covers [Dex::Wire](/tooling/wire-format) for exchanging results and [Dex::Instrumentation](/tooling/instrumentation) for subscribing to notifications. Extras include a [class registry with JSON Schema export](/tooling/registry), [guides for coding agents](/tooling/llm-guides) and [prefixed IDs](/utilities/prefixed-ids).

## A quick taste

When a customer places an order, the app checks stock, saves the order and notifies the warehouse.

### Operations

```ruby
class Order::Place < Dex::Operation
  prop :customer, _Ref(Customer)
  prop :product, _Ref(Product)
  prop :quantity, _Integer(1..)
  prop? :note, String

  success _Ref(Order)
  error :out_of_stock

  def perform
    error!(:out_of_stock) unless product.in_stock?

    order = Order.create!(customer:, product:, quantity:, note:)
    after_commit do
      Order::Placed.publish(order_id: order.id, total: order.total)
    end

    order
  end
end
```

- **`_Ref(Customer)`** accepts a customer or an ID. Given `42`, dexkit calls `Customer.find(42)`.
- **`_Integer(1..)`** requires a positive integer before `perform` runs.
- **`prop?`** makes the note optional. It defaults to `nil`.
- **`success` and `error`** declare the return type and the errors callers can expect. A typo in an error code raises `ArgumentError` when that line runs.
- **`error!`** stops the operation and rolls back its transaction. The caller gets an `Err` from `call`.
- **`after_commit`** publishes the event only once the database commits the order. With Active Record, this callback requires Rails 7.2 or newer.

In a controller, `include Dex::Match` to use `Ok` and `Err` in a `case` expression. The result of `call` tells you whether to redirect to the order or show the form again.

```ruby
case Order::Place.call(customer: 42, product: 7, quantity: 2)
in Ok[order]
  redirect_to order_path(order.id)
in Err(code: :out_of_stock)
  flash[:error] = "Product is out of stock"
  render :new
end
```

`call!` returns the order itself. If the product is out of stock, it raises `Dex::Error`.

```ruby
order = Order::Place.call!(customer: 42, product: 7, quantity: 2)
```

You can also check [guards](/operation/guards) before showing a button, [authorize the call](/operation/authorization) with Pundit or Action Policy and supply the current customer through [context](/operation/context).

The [operation guide](/operation/) covers [tracing](/operation/tracing), [background jobs](/operation/async) and [customizing the pipeline](/operation/pipeline). The [recipes](/operation/recipes/) show how to add advisory locks, idempotency and outcome recording, and how to return validation errors to a form.

### Events

`Order::Place` publishes `Order::Placed`. Each subscriber chooses when to run. The warehouse handler runs in a background job.

```ruby
class Order::Placed < Dex::Event
  prop :order_id, Integer
  prop :total, BigDecimal
end

class NotifyWarehouse < Dex::Event::Handler
  on Order::Placed
  mode :async
  retries 3

  def perform
    WarehouseApi.reserve(event.order_id)
  end
end

Order::Placed.publish(order_id: 1, total: BigDecimal("99.99"))
```

Handlers run inline by default, on the publisher's call stack. You can change the default for the whole application or declare `mode :async` on a handler to use Active Job and retries. In Rails, [load the handlers](/guide/installation#event-handler-loading) so their subscriptions take effect.

Events share a [trace](/event/tracing) with operations. When a handler publishes another event, dexkit records which event caused it. You can also set `caused_by:` explicitly.

### Queries

Support staff can search orders by number or customer email, filter by status and minimum total, and sort the results. The same query works with Active Record and Mongoid.

```ruby
class Order::Query < Dex::Query
  scope { Order.all }

  prop? :q, String
  prop? :status, String
  prop? :total_min, Integer

  filter :q, :contains, columns: [:number, :customer_email]
  filter :status
  filter :total_min, :gte, column: :total

  sort :created_at, :total, default: "-created_at"
end

orders = Order::Query.call(q: "ACME", status: "pending", sort: "-total")
```

The `q` filter matches either column. Use [compound sorts](/query/sorting#compound-sorts) to break ties and [`from_params`](/query/rails#from_params) to read controller parameters. The [recipes](/query/recipes/) cover composing queries, joining associated records and filtering by date ranges.

### Forms

For an order with several line items, a form can validate the customer's email and the fields on each item together.

```ruby
class Order::Form < Dex::Form
  field :customer_email, :string
  field? :note, :string

  nested_many :line_items do
    field :product_id, :integer
    field :quantity, :integer, default: 1
  end
end

form = Order::Form.new(params.require(:order))
```

`field` adds a presence check. `field?` makes a field optional. Active Model casts the submitted values, and `form.valid?` checks the nested items too. The form supports `_destroy`, `form_with` and `fields_for` without requiring `accepts_nested_attributes_for` on the model.

### Webhooks

A provider class such as [`StripeWebhook`](/webhook/recipes/stripe) verifies the signature and routes each request. The handler for a successful charge declares which fields it needs from Stripe's payload.

```ruby
class Stripe::ChargeSucceeded < StripeWebhook
  on "charge.succeeded"

  prop :charge_id, String, at: "data.object.id"
  prop :amount, Integer, at: "data.object.amount"

  def perform
    order = Order.find_by!(stripe_charge_id: charge_id)
    Order::MarkPaid.new(order: order).call!
  end
end
```

[Dex::Webhook](/webhook/) can recognize duplicate deliveries, store requests for background processing and recover interrupted work when a claim expires. You can [test each handler](/webhook/testing) separately from signature verification.

### Testing

With the [Minitest helpers](/guide/installation#test-setup) loaded, `testing` sets the operation for the test class. These examples use a customer and two products from the test setup.

```ruby
class PlaceOrderTest < Minitest::Test
  testing Order::Place

  def test_places_order
    result = call_operation(
      customer: customer.id, product: product.id,
      quantity: 2
    )
    assert_ok result
  end

  def test_rejects_out_of_stock
    result = call_operation(customer: customer.id,
      product: out_of_stock_product.id, quantity: 1)
    assert_err result, :out_of_stock
  end
end
```

## Why

Rails apps often have their own conventions for service objects, events and forms. Even within one app, one service might return `false` on failure while another raises an exception or adds errors to a model. With dexkit, callers can use the same result handling and test helpers for placing an order, cancelling it or issuing a refund.

Read more about the thinking behind these choices in the [Design Philosophy](/guide/philosophy).

## Supported ORMs

dexkit supports **Active Record** and **Mongoid** for queries, model references, events and forms. Dex manages transactions only with Active Record. In Mongoid-only apps, operations run without a transaction and `after_commit` runs immediately after a successful operation. For multi-document transactions, use `Mongoid.transaction` inside `perform`.

## Next steps

- [Design Philosophy](/guide/philosophy) – what to declare and when dexkit checks it
- [Installation](/guide/installation) – add the gem and configure your app
- [Operation Overview](/operation/) – typed service objects
- [Func Overview](/func/) – calculations with typed inputs and results
- [Event Overview](/event/) – domain events and handlers
- [Query Overview](/query/) – declarative filtering and sorting
- [Form Overview](/form/) – form objects with typed fields
- [Webhook Overview](/webhook/) – verify and handle provider requests
- [Tool Overview](/tool/) – operations and queries as LLM-callable tools
- [Authorization](/operation/authorization) – check who may run an operation
- [Kiosk](/tooling/kiosk) – expose operations and queries to AI agents and external callers
- [Registry & Export](/tooling/registry) – introspect and export what your app declares
