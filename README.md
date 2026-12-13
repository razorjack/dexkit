# dexkit

Typed patterns for Rails, crafted for DX. Equip to gain +4 DEX.

**[Documentation](https://dex.razorjack.net)** · **[Design Philosophy](https://dex.razorjack.net/guide/philosophy)** · **[DX Meets AI](https://dex.razorjack.net/guide/ai)**

> **Pre-1.0.** Active development. The public API may change between minor versions.

Five base classes with contracts that enforce themselves:

- **[Dex::Operation](https://dex.razorjack.net/operation/)** – typed service objects with structured errors, transactions, and async execution
- **[Dex::Func](https://dex.razorjack.net/func/)** – computations with the same props and errors as Operation, without the transaction/callback/async machinery
- **[Dex::Event](https://dex.razorjack.net/event/)** – immutable domain events with pub/sub, async handlers, and causality tracing
- **[Dex::Query](https://dex.razorjack.net/query/)** – declarative filters and sorts for ActiveRecord and Mongoid scopes
- **[Dex::Form](https://dex.razorjack.net/form/)** – form objects with typed fields, nested forms, and Rails form builder compatibility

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
guard :account_suspended, "Customer account is suspended" do
  customer.suspended?
end

Order::Place.callable?(customer: customer, product: product, quantity: 1)
# => true / false
```

### Authorization & exposure

Guards ask "can this run?"; authorization asks "may *this caller* do this?" Declare it, wire a policy bridge (Pundit, Action Policy, or your own), and denial raises `Dex::NotAuthorized` – never a pattern-matchable `Err`:

```ruby
class Order::Cancel < Dex::Operation
  prop :order, _Ref(Order, scope: :authorized)   # resolves through the caller's scope

  authorize subject: Order, to: :cancel          # may this caller cancel orders?
  authorize :order                               # OrderPolicy#cancel?(this order)

  def perform = order.update!(status: :cancelled)
end

Dex.with_actor(current_user) { Order::Cancel.call(order: 42) }
```

To hand operations and queries to an AI agent, MCP server, or public API, expose a **[Kiosk](https://dex.razorjack.net/tooling/kiosk)** – an actor-aware collection with per-item projections and exactly one `Ok`/`Err` return contract:

```ruby
class AgentKiosk < Dex::Kiosk
  operation Order::Cancel, as: "cancel_order",
    visible: :authorized, params: %i[order],
    serialize: ->(o) { o.slice(:id, :status) },
    errors: { out_of_stock: "Out of stock" }
end

chat.with_tools(*Dex::Tool.for(AgentKiosk))   # RubyLLM, MCP, HTTP – your choice
```

A kiosk scrubs every outcome: unprojected values, raw error messages, and denials never reach the caller.

### Prescriptive errors

Every mistake tells you what went wrong, why, and what to do instead:

```ruby
error!(:not_found)
# => ArgumentError: Order::Place called error! with undeclared code
#    :not_found. Declared codes: [:out_of_stock]. Declare it with
#    `error :not_found` or use a declared code.

prop :email, 123
# => ArgumentError: Property :email expects a type (Class, Literal
#    type, Range, Regexp - anything implementing ===), got the literal
#    value 123 (Integer). Did you mean _Integer or Integer?
```

### And more

[Ambient context](https://dex.razorjack.net/operation/context), [unified tracing](https://dex.razorjack.net/operation/tracing) with [Stripe-style IDs](https://dex.razorjack.net/utilities/prefixed-ids), [async execution](https://dex.razorjack.net/operation/async) with [identity transport](https://dex.razorjack.net/operation/authorization#async-identity-across-the-queue), [explain](https://dex.razorjack.net/operation/explain) for preflight checks, [callbacks](https://dex.razorjack.net/operation/callbacks), a [customizable pipeline](https://dex.razorjack.net/operation/pipeline) with [custom layers](https://dex.razorjack.net/operation/pipeline), [copy-ready recipes](https://dex.razorjack.net/operation/recipes/) for locking/idempotency/recording, [registry & export](https://dex.razorjack.net/tooling/registry), [notification hooks](https://dex.razorjack.net/tooling/instrumentation) and [integration primitives](https://dex.razorjack.net/tooling/integration) (including [Dex::Wire](https://dex.razorjack.net/tooling/wire-format) for outcome serialization and [strict projection](https://dex.razorjack.net/tooling/wire-strict)), and [kiosk-based LLM tool integration](https://dex.razorjack.net/tool/) for operations and queries.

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

  prop? :q, String
  prop? :status, String
  prop? :total_min, Integer

  filter :q, :contains, columns: [:number, :customer_email]
  filter :status
  filter :total_min, :gte, column: :total

  sort :created_at, :total, default: "-created_at"
end

Order::Query.call(q: "ACME", status: "pending", sort: "-total")
```

For search forms, [`from_params`](https://dex.razorjack.net/query/rails) drops malformed values so defaults apply. For API input, [`from_serialized`](https://dex.razorjack.net/query/from-serialized) raises `Dex::InvalidInput` with the failing key or array index. Both return a query instance. Call `resolve` to get the relation.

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

## Webhooks

```ruby
# app/webhooks/stripe_webhook.rb – the provider base owns the envelope
class StripeWebhook < Dex::Webhook
  source :stripe

  verify do
    Stripe::Webhook::Signature.verify_header(
      raw_body, headers["Stripe-Signature"],
      Rails.application.credentials.stripe_webhook_secret
    )
  rescue Stripe::SignatureVerificationError
    false
  end

  route { payload["type"] }
  dedup { payload["id"] }
end

# app/webhooks/stripe/charge_succeeded.rb – one class per provider event
class Stripe::ChargeSucceeded < StripeWebhook
  on "charge.succeeded"

  prop :charge_id, String, at: "data.object.id"
  prop :amount, Integer, at: "data.object.amount"

  discard :unknown_order, "No order references this charge"

  def perform
    order = Order.find_by(stripe_charge_id: charge_id)
    discard!(:unknown_order) unless order
    Order::MarkPaid.new(order: order).call!
  end
end

# config/routes.rb
post "webhooks/stripe", to: StripeWebhook.endpoint
```

Verification is required and strictly boolean, deliveries are deduplicated
through leased, fenced claims, `mode :async` acks 202 only after the
snapshot is durably persisted, and `Dex::Webhook.recover` re-drives
anything a crash left behind.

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

### Tell your coding agent

dexkit ships guides for coding agents inside the gem. `bin/rails dex:guides` lists them with their paths and sizes. Paste this block into your app's root `AGENTS.md` (or `CLAUDE.md`), then delete the line for every pattern your app doesn't use:

```markdown
## dexkit

This app uses [dexkit](https://dex.razorjack.net) for the patterns listed
below. Your training data may not cover dexkit, and its API changes between
releases. Before you write, call or test code that uses one of these
patterns, run `bin/rails dex:guides` and read the guide named next to it.

- `Dex::Operation` – `OPERATION.md`
- `Dex::Func` – `FUNC.md`
- `Dex::Event` and `Dex::Event::Handler` – `EVENT.md`
- `Dex::Form` – `FORM.md`
- `Dex::Query` – `QUERY.md`
- `Dex::Webhook` – `WEBHOOK.md`
- `Dex::Kiosk` and `Dex::Tool` – `TOOL.md`
- Wire formats, strict input, instrumentation – `PRIMITIVES.md`

This list is complete. Do not introduce a dexkit pattern that is missing
from it.
```

## License

MIT
