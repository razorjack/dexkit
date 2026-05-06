# dexkit

Typed patterns for Rails, crafted for DX. Equip to gain +4 DEX.

**[Documentation](https://dex.razorjack.net)** · **[Design Philosophy](https://dex.razorjack.net/guide/philosophy)** · **[DX Meets AI](https://dex.razorjack.net/guide/ai)**

> **Pre-1.0.** Active development. The public API may change between minor versions.

Six base classes with contracts that enforce themselves:

- **[Dex::Operation](https://dex.razorjack.net/operation/)** – typed service objects with structured errors, transactions, and async execution
- **[Dex::Func](https://dex.razorjack.net/func/)** – computations with the same props and errors as Operation, without the transaction/callback/async machinery
- **[Dex::Event](https://dex.razorjack.net/event/)** – immutable domain events with pub/sub, async handlers, and causality tracing
- **[Dex::Query](https://dex.razorjack.net/query/)** – declarative filters and sorts for ActiveRecord and Mongoid scopes
- **[Dex::Form](https://dex.razorjack.net/form/)** – form objects with typed fields, nested forms, and Rails form builder compatibility
- **[Dex::Lifecycle](https://dex.razorjack.net/lifecycle/)** – state machines for ActiveRecord and Mongoid models with named transitions, on-record history, and dexkit-native tracing

## Operations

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

    order = Order.create!(customer: customer, product: product, quantity: quantity, note: note)

    after_commit { Order::Placed.publish(order_id: order.id, total: order.total) }

    order
  end
end

result = Order::Place.new(customer: 42, product: 7, quantity: 2).call
```

Here's what you got:

- **`_Ref(Customer)`** accepts a Customer instance or an ID – the record is auto-fetched
- **`_Integer(1..)`** guarantees a positive integer before `perform` runs
- **`prop?`** marks optional inputs (nil by default)
- **`success` / `error`** declare the contract – typos in error codes raise `ArgumentError`
- **`error!`** halts execution, rolls back the transaction, returns a structured error
- **`after_commit`** fires only after the transaction succeeds – safe for emails, webhooks, events

### Pattern matching

`.call` returns `Ok` or `Err` instead of raising. `.call!` returns the raw value or raises `Dex::Error`. `case/in` is exhaustive – miss an error code and Ruby crashes with the operation name, the code, and every declared code:

```ruby
case Order::Place.new(customer: 42, product: 7, quantity: 2).call
in Ok[order]
  redirect_to order_path(order.id)
in Err(code: :out_of_stock)
  flash[:error] = "Product is out of stock"
  render :new
end
```

### Guards

Inline precondition checks with introspection — ask "can this run?" from views and controllers:

```ruby
guard :active_customer, "Customer account must be active" do
  !customer.suspended?
end

Order::Place.callable?(customer: customer, product: product, quantity: 1)
# => true / false
```

### Prescriptive errors

Every mistake tells you what went wrong, why, and what to do instead:

```ruby
error!(:not_found)
# => ArgumentError: Order::Place declares unknown error code :not_found.
#    Declared codes: [:out_of_stock]

prop :email, 123
# => Literal::TypeError: expected a type, got 123 (Integer)
```

### And more

[Ambient context](https://dex.razorjack.net/operation/context), [unified tracing](https://dex.razorjack.net/operation/tracing) with [Stripe-style IDs](https://dex.razorjack.net/utilities/prefixed-ids), [async execution](https://dex.razorjack.net/operation/async), [explain](https://dex.razorjack.net/operation/explain) for preflight checks, [callbacks](https://dex.razorjack.net/operation/callbacks), a [customizable pipeline](https://dex.razorjack.net/operation/pipeline) with [custom layers](https://dex.razorjack.net/operation/pipeline), [copy-ready recipes](https://dex.razorjack.net/operation/recipes/) for locking/idempotency/recording, [registry & export](https://dex.razorjack.net/tooling/registry), [notification hooks](https://dex.razorjack.net/tooling/instrumentation) and [integration primitives](https://dex.razorjack.net/tooling/integration) (including [Dex::Wire](https://dex.razorjack.net/tooling/wire-format) for outcome serialization), and [LLM tool integration](https://dex.razorjack.net/tool/) for operations and queries.

## Events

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

## Queries

```ruby
class Order::Query < Dex::Query
  scope { Order.all }

  prop? :status, String
  prop? :total_min, Integer

  filter :status
  filter :total_min, :gte, column: :total

  sort :created_at, :total, default: "-created_at"
end

Order::Query.call(status: "pending", sort: "-total")
```

## Forms

```ruby
class Order::Form < Dex::Form
  field :customer_email, :string
  field? :note, :string

  nested_many :line_items do
    field :product_id, :integer
    field :quantity, :integer, default: 1
  end
end
```

## Lifecycle

```ruby
class Order::Lifecycle < Dex::Lifecycle
  model Order
  history :transitions

  state :draft, initial: true
  state :pending
  state :confirmed
  state :cancelled

  transition :submit,  from: :draft,                         to: :pending
  transition :confirm, from: :pending,                       to: :confirmed
  transition :cancel,  from: [:draft, :pending, :confirmed], to: :cancelled

  guard :submit, :no_items, "Order must have at least one item" do
    record.items.empty?
  end

  before :confirm do
    record.confirmed_at = Time.current
  end
end

class Order < ApplicationRecord
  include Order::Lifecycle.mixin
end

order.lifecycle.submit!                # => "pending"
order.lifecycle.submit                 # => Dex::Ok[state] / Dex::Err[error]
order.lifecycle.can_submit?            # => true / false
order.lifecycle.available_transitions  # => [:submit, :cancel]
order.lifecycle.history                # => [#<HistoryEntry state="pending" via="submit" at=...>]

Order.in_state(:pending)
Order.history_contains(via: "submit")
```

Staging lets a transition apply in memory and flush `after` callbacks on the next successful commit, useful for combining a state change with other attribute edits in a single save:

```ruby
post.title = "Updated"
post.lifecycle.stage.submit           # state changes in memory; after callbacks deferred
post.save!                            # one UPDATE; after_submit fires after commit
```

## Testing

```ruby
class PlaceOrderTest < Minitest::Test
  testing Order::Place

  def test_places_order
    result = call_operation(customer: customer.id, product: product.id, quantity: 2)
    assert_ok result
  end

  def test_rejects_out_of_stock
    result = call_operation(customer: customer.id,
      product: out_of_stock_product.id, quantity: 1)
    assert_err result, :out_of_stock
  end
end
```

## Installation

```ruby
gem "dexkit"
```

```bash
rake dex:guides  # install LLM-optimized guides as AGENTS.md in your app directories
```

## License

MIT
