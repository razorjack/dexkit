# Dex::Event and Dex::Event::Handler

Publish a change once and let each subscriber decide when to run. Load the handler classes before publishing so their `on` declarations register. See the [event guide](https://dex.razorjack.net/event/).

## Defining an event

```ruby
class OrderPlaced < Dex::Event
  prop :order_id, Integer
  prop :total, BigDecimal
  prop? :coupon_code, String
end
```

---

## Properties and metadata

Typed, immutable value objects. Props defined with `prop` (required) and `prop?` (optional). Same type system as `Dex::Operation`.

```ruby
class UserCreated < Dex::Event
  prop :user_id, Integer
  prop :email, String
  prop? :referrer, String
end
```

Reserved names: `id`, `timestamp`, `trace_id`, `caused_by_id`, `caused_by`, `event_ancestry`, `context`, `publish`, `metadata`, `as_json`, `props_to_h`.

Dex freezes the event and copies and freezes hashes, arrays and strings in its props. Other objects remain shared. Store values directly if subscribers need a snapshot.

### Literal Types Cheatsheet

Same types as Operation – `String`, `Integer`, `_Integer(1..)`, `_Array(String)`, `_Union("a", "b")`, `_Nilable(String)`, `_Ref(Model)`, etc. `_Ref` props coerce IDs to records, also inside `_Nilable` and `_Array` (element-wise); `lock:` and `scope:` are Operation-only.

---

## App Base Classes

Put shared context on an event base class and shared callbacks or transaction settings on a handler base class.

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

---

## Publishing

```ruby
# Class-level (most common)
OrderPlaced.publish(order_id: 1, total: BigDecimal("99.99"))

# Instance-level
event = OrderPlaced.new(order_id: 1, total: BigDecimal("99.99"))
event.publish

# With causality
OrderPlaced.publish(order_id: 1, total: BigDecimal("99.99"), caused_by: parent_event)
```

Both forms return the event instance – useful for grabbing its `id` or chaining `caused_by:`.

Both forms return the event. Each subscriber chooses its own mode.

---

## Handling

Handlers are classes that subscribe to events. Subscription is automatic via `on`:

```ruby
class NotifyWarehouse < Dex::Event::Handler
  on OrderPlaced
  on OrderUpdated            # subscribe to multiple events

  def perform
    event                    # accessor – the event instance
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

A subscription also receives subclasses of the named event. Subscribe to an application base event to audit all its descendants.

### Execution Mode

The default mode is `:inline`. A handler can override the default with `mode :async`.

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

An inline handler runs on the publisher's call stack. Its exception can roll back a transaction around publication.

Async handlers require Active Job. With Active Record on Rails 7.2+, Dex waits for the outermost commit to enqueue. A rollback cancels deferred jobs. Without that support or an open transaction, Dex enqueues immediately.

Mode is inherited – a subclass can override parent mode. Project-wide default:

```ruby
Dex.configure { |c| c.event_handler_mode = :async }   # default: :inline
```

Resolution order: block override (see below) > explicit DSL > inherited from parent > `Dex.configuration.event_handler_mode` > `:inline`.

### Block-scoped override (bulk ops)

`Dex::Event.with_handler_mode` overrides the mode of all handlers inside a block. Running an async handler inline skips its retry settings.

```ruby
Dex::Event.with_handler_mode(:inline) do
  Order.find_each { |o| Order::Repriced.publish(order_id: o.id) }
end
```

Nested blocks use the innermost setting. Dex restores the previous value on exit, even if a block raises. Suppressed events still skip dispatch.

### Loading Handlers (Rails)

Handlers must be loaded for `on` to register. Standard pattern:

```ruby
# config/initializers/events.rb
Rails.application.config.to_prepare do
  Dex::Event::Bus.clear!
  Rails.autoloaders.main.eager_load_dir(Rails.root.join("app/event_handlers"))
end
```

Use Zeitwerk's `eager_load_dir` inside `to_prepare` to register subscriptions again after a reload.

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

A retry starts a new job, so subscribe to `:handler_retrying` to observe intermediate failures. When retries run out, the exception reaches the job backend.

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

Handlers start no transaction by default. Declare `transaction` to group writes. Use `after_commit` to defer work until a successful commit. A rollback discards those callbacks.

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
  OrderPlaced.publish(order_id: 1, total: BigDecimal("99.99"))
end

# Explicit event-to-event causality
order_placed = OrderPlaced.new(order_id: 1, total: BigDecimal("99.99"))
InventoryReserved.publish(order_id: 1, caused_by: order_placed)
```

Publishing from a handler records its source event as the cause by default. `event_ancestry` lists ancestor IDs, and `trace_id` links the events with operations and handlers.

---

## Suppression

Prevent events from being published (useful in tests, migrations, bulk ops):

```ruby
Dex::Event.suppress { import_orders }                         # suppress all events
Dex::Event.suppress(OrderPlaced) { import_orders }             # suppress specific class
Dex::Event.suppress(OrderPlaced, UserCreated) { import_orders } # suppress multiple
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

If persistence fails, publication still proceeds. The event store can therefore omit a published event.

---

## Ambient Context

Dex resolves mapped values when constructing the event, even when you publish it later.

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

Handlers receive the event with everything already set – no `context` needed on handlers:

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

Load the helpers in the test suite.

### Capturing Events

Captures events instead of dispatching handlers:

```ruby
def test_publishes_order_placed
  capture_events do
    OrderPlaced.publish(order_id: 1, total: BigDecimal("99.99"))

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
