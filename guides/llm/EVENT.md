# Dex::Event — LLM Reference

Compact reference for AI coding agents. Full docs: https://dex.razorjack.net/event/ · Source: https://github.com/razorjack/dexkit

This guide ships inside the gem and matches the installed dexkit version. `bin/rails dex:guides` lists every guide with its path and size.

---

## Reference Event

All examples below build on this event unless noted otherwise:

```ruby
class OrderPlaced < Dex::Event
  prop :order_id, Integer
  prop :total, BigDecimal
  prop? :coupon_code, String
end
```

---

## Defining Events

Typed, immutable value objects. Props defined with `prop` (required) and `prop?` (optional). Same type system as `Dex::Operation`.

```ruby
class UserCreated < Dex::Event
  prop :user_id, Integer
  prop :email, String
  prop? :referrer, String
end
```

Reserved names: `id`, `timestamp`, `trace_id`, `caused_by_id`, `caused_by`, `event_ancestry`, `context`, `publish`, `metadata`, `as_json`, `props_to_h`.

Events are frozen after creation, payload included: Hash, Array, and String prop values are copied and frozen (`event.tags << x` raises `FrozenError`, and mutating the caller's array after `new` doesn't reach the event); other objects such as `_Ref` models are shared, not frozen. Metadata values are frozen too. Each gets auto-generated `id` (`ev_...`), `timestamp` (UTC), `trace_id` (`tr_...` by default), optional `caused_by_id`, and `event_ancestry` (ordered ancestor event IDs).

### Literal Types Cheatsheet

Same types as Operation — `String`, `Integer`, `_Integer(1..)`, `_Array(String)`, `_Union("a", "b")`, `_Nilable(String)`, `_Ref(Model)`, etc. `_Ref` props coerce IDs to records, also inside `_Nilable` and `_Array` (element-wise); `lock:` and `scope:` are Operation-only.

---

## App Base Classes

- **Events** rarely need a shared base — they're value objects. If one is useful, the canonical home is `app/events/event.rb`, named `Event`.
- **Handlers** more often do (shared transaction default, metrics layer, global callbacks). Canonical home is `app/event_handlers/handler.rb`, named `Handler`.

```ruby
# app/events/event.rb
class Event < Dex::Event
end

# app/event_handlers/handler.rb
class Handler < Dex::Event::Handler
  transaction
end

class Order::Placed < Event
  prop :order_id, Integer
end

class NotifyWarehouse < Handler
  on Order::Placed
  mode :async
  retries 3

  def perform
    WarehouseApi.notify(event.order_id)
  end
end
```

Bare singular names — no `Application` prefix. The file path carries the signal. Most events inherit directly from `Dex::Event`, and many apps never need a `Handler` base either. Qualify on collision: `class MyApp::Event < Dex::Event`, `class MyApp::Handler < Dex::Event::Handler`.

---

## Publishing

```ruby
# Class-level (most common)
OrderPlaced.publish(order_id: 1, total: 99.99)

# Instance-level
event = OrderPlaced.new(order_id: 1, total: 99.99)
event.publish

# With causality
OrderPlaced.publish(order_id: 1, total: 99.99, caused_by: parent_event)
```

Both forms return the event instance – useful for grabbing its `id` or chaining `caused_by:`.

Publishers don't pick the execution model – each subscribed handler runs in its own declared mode (`mode :inline` or `mode :async`, see below). Handler failures in inline mode propagate to the publisher and share its transaction; handler failures in async mode are isolated to the job.

---

## Handling

Handlers are classes that subscribe to events. Subscription is automatic via `on`:

```ruby
class NotifyWarehouse < Dex::Event::Handler
  on OrderPlaced
  on OrderUpdated            # subscribe to multiple events

  def perform
    event                    # accessor — the event instance
    event.order_id           # typed props
    event.id                 # prefixed event ID (ev_...)
    event.timestamp          # Time (UTC)
    event.caused_by_id       # parent event ID (if traced)
    event.trace_id           # shared trace / correlation ID
    event.event_ancestry     # ordered ancestor event IDs
  end
end
```

**Multi-event handlers**: A single handler can subscribe to multiple event types.

**Hierarchy matching**: `on` matches subclasses too – subscribing to a parent event class receives every descendant. Subscribing to an app-level base event class makes a catch-all handler (audit logs, event mirrors).

### Execution Mode

Each handler declares how it runs: inline in the publisher's call stack, or async via ActiveJob. Default is `:inline` (no infrastructure required). DSL is `mode :inline` or `mode :async`.

```ruby
class AuditTrail < Dex::Event::Handler
  on OrderPlaced
  mode :inline                    # runs in publisher's call stack

  def perform
    AuditLog.record(event)
  end
end

class SendReceipt < Dex::Event::Handler
  on OrderPlaced
  mode :async                     # dispatched via ActiveJob
  retries 3

  def perform
    Mailer.receipt(event.order_id).deliver_later
  end
end
```

`mode :inline` semantics: shares the publisher's transaction, handler exceptions propagate to the publisher, `retries` is not applicable (declaring `retries` on an inline handler raises `ArgumentError`).

`mode :async` semantics: dispatched via ActiveJob, runs in its own execution context, `retries` configures retry behavior. Enqueue inside an open DB transaction defers until the outermost commit and is dropped on rollback (requires Rails 7.2+ with ActiveRecord; immediate otherwise) – async handlers never race ahead of uncommitted data and never run for rolled-back events. Declaring `mode :async` when ActiveJob is not loaded raises `LoadError` at class load.

Mode is inherited – a subclass can override parent mode. Project-wide default:

```ruby
Dex.configure { |c| c.event_handler_mode = :async }   # default: :inline
```

Resolution order: block override (see below) > explicit DSL > inherited from parent > `Dex.configuration.event_handler_mode` > `:inline`.

### Block-scoped override (bulk ops)

`Dex::Event.with_handler_mode(:inline|:async) { ... }` overrides the declared mode for every handler dispatched inside the block. Intended for backfills, data migrations, and one-shot admin scripts:

```ruby
Dex::Event.with_handler_mode(:inline) do
  Order.find_each { |o| Order::Repriced.publish(order_id: o.id) }
end
```

Restores previous setting on block exit or exception; nests (inner wins). Suppression still wins – suppressed events are skipped before the override is consulted. Use sparingly: the override bypasses handler-author decisions about retries and transactional coupling.

### Loading Handlers (Rails)

Handlers must be loaded for `on` to register. Standard pattern:

```ruby
# config/initializers/events.rb
Rails.application.config.to_prepare do
  Dex::Event::Bus.clear!
  Rails.autoloaders.main.eager_load_dir(Rails.root.join("app/event_handlers"))
end
```

`eager_load_dir` (not `require`) so handler loading survives code reloads – `require` no-ops once a file is in `$LOADED_FEATURES`, leaving the bus empty after the first reload.

### Retries

`retries` is async-only – declaring `retries` on an inline handler raises `ArgumentError`.

```ruby
class ProcessPayment < Dex::Event::Handler
  on PaymentReceived
  mode :async
  retries 3                              # exponential backoff (1s, 2s, 4s)
  retries 3, wait: 10                    # fixed 10s between retries
  retries 3, wait: ->(attempt) { attempt * 5 }  # custom delay

  def perform
    # ...
  end
end
```

When retries exhausted, exception propagates normally. Retried attempts look like successful runs to the queue backend (each retry is a fresh job) – subscribe to the `:handler_retrying` instrumentation notification (`class:`, `event_class:`, `event_id:`, `attempt_number:`, `delay:`, `error:`) for error tracking of intermediate failures.

### Callbacks

Same `before`/`after`/`around` DSL as operations:

```ruby
class ProcessPayment < Dex::Event::Handler
  on PaymentReceived

  before :log_start
  after :log_end

  around ->(cont) {
    Instrumentation.measure("payment") { cont.call }
  }

  def perform
    PaymentGateway.charge(event.amount)
  end

  private

  def log_start = Rails.logger.info("Processing payment...")
  def log_end = Rails.logger.info("Payment processed")
end
```

Callbacks are inherited. Child handlers run parent callbacks first.

### Transactions

Handlers can opt into database transactions and deferred `after_commit`:

```ruby
class FulfillOrder < Dex::Event::Handler
  on OrderPlaced
  transaction

  def perform
    order = Order.find(event.order_id)
    order.update!(status: "fulfilled")

    after_commit { Shipment::Ship.new(order_id: order.id).async.call }
  end
end
```

Transactions are **disabled by default** on handlers (unlike operations). Opt in with `transaction`. The `after_commit` block defers until the transaction commits; on exception, deferred blocks are discarded. Transactions are ActiveRecord-only – in Mongoid-only apps, `after_commit` fires immediately after handler success.

### Custom Pipeline

Handlers support the same `use` DSL as operations for adding custom layers:

```ruby
class Monitored < Dex::Event::Handler
  use MetricsLayer, as: :metrics

  def perform
    # ...
  end
end
```

Default handler pipeline: `[:transaction, :callback]`.

---

## Tracing (Causality)

Events participate in the unified `Dex::Trace` used by operations and handlers. All events in a trace share the same `trace_id`.

```ruby
# Install identity at the request/job boundary (auto-mirrored into the trace)
Dex.with_actor(current_user) do
  OrderPlaced.publish(order_id: 1, total: 99.99)
end

# Explicit event-to-event causality
order_placed = OrderPlaced.new(order_id: 1, total: 99.99)
InventoryReserved.publish(order_id: 1, caused_by: order_placed)
```

When an event is published inside a handler, the handler's event becomes the cause automatically. Explicit `caused_by:` sets `caused_by_id` and appends to `event_ancestry`.

---

## Suppression

Prevent events from being published (useful in tests, migrations, bulk ops):

```ruby
Dex::Event.suppress { ... }                         # suppress all events
Dex::Event.suppress(OrderPlaced) { ... }             # suppress specific class
Dex::Event.suppress(OrderPlaced, UserCreated) { ... } # suppress multiple
```

Suppression is block-scoped and nestable. Child classes are suppressed when parent is.

---

## Persistence (Optional)

Store events to database when configured:

```ruby
Dex.configure do |c|
  c.event_store = EventRecord   # Dex passes trace fields when the model supports them
end
```

```ruby
create_table :event_records, id: :string do |t|
  t.string :trace_id
  t.string :actor_type
  t.string :actor_id
  t.jsonb  :trace
  t.string :event_type
  t.jsonb  :payload
  t.jsonb  :metadata
  t.timestamps
end
```

Mongoid stores work too:

```ruby
class EventRecord
  include Mongoid::Document
  include Mongoid::Timestamps

  field :_id, type: String
  field :trace_id, type: String
  field :actor_type, type: String
  field :actor_id, type: String
  field :trace, type: Array
  field :event_type, type: String
  field :payload, type: Hash
  field :metadata, type: Hash
end
```

Persistence failures are silently rescued — they never halt event publishing.

---

## Ambient Context

Events use the same `context` DSL as operations. Context-mapped props are captured when the event is **constructed** (publish time for `Class.publish`, `new` time for a prebuilt event) and stored as regular props on the event – handlers don't need ambient context, they read from the event.

```ruby
class Order::Placed < Dex::Event
  prop :order_id, Integer
  prop :customer, _Ref(Customer)
  context customer: :current_customer   # resolved when the event is built
end

# In a controller with Dex.with_context(current_customer: customer):
Order::Placed.publish(order_id: 1)   # customer auto-filled from context

# Or pass explicitly:
Order::Placed.publish(order_id: 1, customer: customer)
```

Handlers receive the event with everything already set — no `context` needed on handlers:

```ruby
class AuditTrail < Dex::Event::Handler
  on Order::Placed

  def perform
    AuditLog.create!(customer: event.customer, action: "placed", order_id: event.order_id)
  end
end
```

**Resolution order:** explicit kwarg → ambient context → prop default → TypeError.

**Introspection:** `MyEvent.context_mappings` returns the mapping hash.

---

## Configuration

```ruby
# config/initializers/dexkit.rb
Dex.configure do |config|
  config.event_store = nil               # model for persistence (default: nil)
  config.event_handler_mode = :inline    # default mode for handlers (:inline or :async)
end
```

Everything works without configuration.

---

## Testing

```ruby
# test/test_helper.rb
require "dex/event/test_helpers"

class Minitest::Test
  include Dex::Event::TestHelpers
end
```

Not autoloaded — stays out of production.

### Capturing Events

Captures events instead of dispatching handlers:

```ruby
def test_publishes_order_placed
  capture_events do
    OrderPlaced.publish(order_id: 1, total: 99.99)

    assert_event_published(OrderPlaced)
    assert_event_published(OrderPlaced, order_id: 1)
    assert_event_count(OrderPlaced, 1)
    refute_event_published(OrderCancelled)
  end
end
```

Outside `capture_events`, events dispatch to subscribers using each handler's declared mode.

### Assertions

```ruby
# Published
assert_event_published(EventClass)                    # any instance
assert_event_published(EventClass, prop: value)       # with prop match
refute_event_published                                # nothing published
refute_event_published(EventClass)                    # specific class not published

# Count
assert_event_count(EventClass, 3)

# Inline capture + assertion
assert_publishes(EventClass, prop: value) { code_that_publishes }
```

### Suppression in Tests

```ruby
def test_no_side_effects
  Dex::Event.suppress do
    CreateOrder.new(item_id: 1).call!  # events suppressed
  end
end
```

### Complete Test Example

```ruby
class CreateOrderTest < Minitest::Test
  include Dex::Event::TestHelpers

  def test_publishes_order_placed
    capture_events do
      order = CreateOrder.new(item_id: 1, quantity: 2).call!

      assert_event_published(OrderPlaced, order_id: order.id)
      assert_event_count(OrderPlaced, 1)
      refute_event_published(OrderCancelled)
    end
  end

  def test_placing_order_publishes_event
    assert_publishes(OrderPlaced) do
      CreateOrder.new(item_id: 1, quantity: 2).call
    end
  end
end
```

---

## Registry, Export & Description

### Description

Events can declare a human-readable description. Props can include `desc:`:

```ruby
class Order::Placed < Dex::Event
  description "Emitted after an order is successfully placed"

  prop :order_id, Integer, desc: "The placed order"
  prop :total, BigDecimal, desc: "Order total"
end
```

### Registry

```ruby
Dex::Event.registry            # => #<Set: {Order::Placed, Order::Cancelled, ...}>
Dex::Event::Handler.registry   # => #<Set: {NotifyWarehouse, SendConfirmation, ...}>
Dex::Event.deregister(klass)
Dex::Event::Handler.deregister(klass)
```

### Export

```ruby
Order::Placed.to_h
# => { name: "Order::Placed", description: "...", props: { order_id: { type: "Integer", ... } } }

Order::Placed.to_json_schema   # JSON Schema (Draft 2020-12)

NotifyWarehouse.to_h
# => { name: "NotifyWarehouse", events: ["Order::Placed"], mode: :async, retries: 3, ... }

Dex::Event.export                         # all events as hashes
Dex::Event.export(format: :json_schema)   # all as JSON Schema
Dex::Event::Handler.export                # all handlers as hashes
```

---

**End of reference.**
