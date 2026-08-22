---
description: "An overview of dexkit's building blocks – operations, funcs, events, forms, queries, and tools – and how they work together in a Rails app."
---

# Introduction

dexkit gives your Rails app typed base classes for operations, funcs, events, forms, webhooks, queries, and tools – with contracts that enforce themselves at runtime. Equip to gain +4 DEX.

Seven building blocks, each independent – use one or all:

- **[Dex::Operation](/operation/)** – service objects with typed props, structured errors, transactions, and async execution
- **[Dex::Func](/func/)** – computations with the same props and errors as Operation, without the transaction/callback/async machinery
- **[Dex::Event](/event/)** – immutable domain events with pub/sub, async handlers, and causality tracing
- **[Dex::Query](/query/)** – declarative filters and sorts for ActiveRecord and Mongoid scopes
- **[Dex::Form](/form/)** – form objects with typed fields, nested forms, and Rails form builder compatibility
- **[Dex::Webhook](/webhook/)** – the inbound machine boundary: verified, deduplicated, typed translation of provider webhooks
- **[Dex::Tool](/tool/)** – render a kiosk as LLM-callable tools via ruby-llm, typed params and security boundaries included

For exposing your app to the outside world, [Dex::Kiosk](/tooling/kiosk) sits alongside [Dex::Wire](/tooling/wire-format) and [Dex::Instrumentation](/tooling/instrumentation) as an [integration primitive](/tooling/integration) – a declared, actor-aware set of operations and queries for AI agents, MCP servers, and public APIs, backed by operation-level [authorization](/operation/authorization). Plus a handful of [Extras](/tooling/registry) on top – a subclass registry with JSON Schema export, installable LLM-optimized reference guides, Stripe-style prefixed IDs, and notification hooks.

## A quick taste

An e-commerce order flow – from operation to event to form to query.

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

    order = Order.create!(
      customer: customer, product: product,
      quantity: quantity, note: note
    )

    after_commit { Order::Placed.publish(order_id: order.id, total: order.total) }

    order
  end
end
```

That's one class. Here's what you got:

- **`_Ref(Customer)`** accepts a Customer instance or an ID – the record is auto-fetched
- **`_Integer(1..)`** guarantees a positive integer before `perform` runs
- **`prop?`** marks optional inputs (nil by default)
- **`success` / `error`** declare the contract – typos in error codes raise `ArgumentError`
- **`error!`** halts execution, rolls back the transaction, returns a structured error
- **`after_commit`** fires only after the transaction succeeds – safe for emails, webhooks, events

Call it – `.call` returns `Ok` or `Err`:

```ruby
case Order::Place.new(customer: 42, product: 7, quantity: 2).call
in Ok[order]
  redirect_to order_path(order.id)
in Err(code: :out_of_stock)
  flash[:error] = "Product is out of stock"
  render :new
end
```

`_Ref` props accept IDs – `customer: 42` finds `Customer.find(42)` automatically. Use `.call!` when you want the raw value and a raise on failure:

```ruby
order = Order::Place.new(customer: 42, product: 7, quantity: 2).call!
```

And there's more – [guards](/operation/guards) for precondition checks, [authorization](/operation/authorization) with pluggable Pundit/Action Policy bridges, [ambient context](/operation/context) for auto-filling `current_user`, [unified tracing](/operation/tracing) with Stripe-style IDs, [async execution](/operation/async), a [customizable pipeline](/operation/pipeline), and [copy-ready recipes](/operation/recipes/) for locking, idempotency, and outcome recording. See the full [Operation docs](/operation/) for everything.

### Events

Publish domain events, each handler picks its own execution mode:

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

Order::Placed.publish(order_id: 1, total: 99.99)
```

Handlers declare `mode :inline` (runs in the publisher's call stack, zero infra) or `mode :async` (dispatched via ActiveJob, retries apply). Default is `:inline`, configurable project-wide. Events carry [causality tracing](/event/tracing) and share the unified trace stack with operations – `caused_by:` links events in chains, and handler context sets causality automatically.

### Queries

Declarative filtering and sorting for ActiveRecord (and Mongoid) scopes:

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

Multi-column OR search, compound sorts with tiebreakers, `from_params` for controllers, and [copy-ready recipes](/query/recipes/) for composing queries and association joins.

### Forms

User-facing input handling with typed fields, nested forms, and Rails integration:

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

`field` declares required fields with auto-presence validation. `field?` declares optional ones. Type casting, `_destroy` support, and `form_with` / `fields_for` compatibility – no `accepts_nested_attributes_for` needed.

### Webhooks

Form's machine sibling – the boundary for input from external systems instead of humans. Provider bases declare verification and routing; webhook classes declare typed extraction and handling:

```ruby
class Stripe::ChargeSucceeded < StripeWebhook
  on "charge.succeeded"

  prop :charge_id, String, at: "data.object.id"
  prop :amount, Integer, at: "data.object.amount"

  def perform
    order = Order.find_by(stripe_charge_id: charge_id)
    Order::MarkPaid.new(order: order).call!
  end
end
```

Signature verification, delivery deduplication backed by leased claims, durable async execution, and per-event testability – the whole `WebhooksController` mess, replaced by one class per provider event. See [Webhook](/webhook/) for the full story.

### Testing

First-class test helpers keep tests short:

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

Rails apps accumulate the same patterns over and over – service objects, event systems, form objects – but everyone rolls their own. You end up with inconsistent interfaces, manual error handling, no type checking, and testing that's more boilerplate than assertion. dexkit replaces all of that with typed, explicit patterns that the framework enforces for you.

Read more about the thinking behind these choices in the [Design Philosophy](/guide/philosophy).

## Supported ORMs

dexkit works with both **ActiveRecord** and **Mongoid**. Queries, model references, events, and forms adapt to your ORM automatically. Transactions are ActiveRecord-only – in Mongoid-only apps, operations run without a transaction wrapper, and `after_commit` fires immediately after success. If you need Mongoid transactions, use `Mongoid.transaction` directly inside `perform`.

## Next steps

- [Design Philosophy](/guide/philosophy) – why explicit, typed, and mechanically enforced
- [Installation](/guide/installation) – add the gem and configure your app
- [Operation Overview](/operation/) – typed service objects
- [Func Overview](/func/) – side-effect-free computations
- [Event Overview](/event/) – domain events and handlers
- [Query Overview](/query/) – declarative filtering and sorting
- [Form Overview](/form/) – form objects with typed fields
- [Webhook Overview](/webhook/) – the inbound machine boundary
- [Tool Overview](/tool/) – operations and queries as LLM-callable tools
- [Authorization](/operation/authorization) – who may run what, enforced by the executor
- [Kiosk](/tooling/kiosk) – expose operations and queries to AI agents and external callers
- [Registry & Export](/tooling/registry) – introspect and export what your app declares
