---
description: Dex::Event::Handler — subscribe to events with handler classes that support retries, callbacks, transactions, and async dispatch.
---

# Handling Events

## Defining a handler

Subclass `Dex::Event::Handler` and implement `perform`:

```ruby
class NotifyWarehouse < Dex::Event::Handler
  on Order::Placed

  def perform
    WarehouseApi.notify(event.order_id)
  end
end
```

The `event` accessor gives you the published event instance with all typed props.

## Multi-event handlers

Subscribe to multiple events in one handler:

```ruby
class AuditLogger < Dex::Event::Handler
  on Order::Placed
  on Order::Cancelled
  on Order::Paid

  def perform
    AuditLog.create!(
      event_type: event.class.name,
      event_id: event.id,
      timestamp: event.timestamp
    )
  end
end
```

## Subscribing to a parent event class

`on` matches by class hierarchy – a handler subscribed to a parent event class also receives every subclass:

```ruby
class Order::PriorityPlaced < Order::Placed
  prop :sla_hours, Integer
end

class NotifyWarehouse < Dex::Event::Handler
  on Order::Placed   # also fires for Order::PriorityPlaced

  def perform
    WarehouseApi.notify(event.order_id)
  end
end
```

Pair this with an [app base event class](./#app-base-classes) to build catch-all handlers (audit logs, event mirrors) without listing every event class.

## Execution mode

Each handler declares how it runs with `mode :inline` (in the publisher's call stack) or `mode :async` (dispatched via ActiveJob). The default is `:inline`, so zero infrastructure is needed to get started.

```ruby
class AuditTrail < Dex::Event::Handler
  on Order::Placed
  mode :inline                    # runs in publisher's call stack

  def perform
    AuditLog.record(event)
  end
end

class SendReceipt < Dex::Event::Handler
  on Order::Placed
  mode :async                     # dispatched via ActiveJob
  retries 3

  def perform
    Mailer.receipt(event.order_id).deliver_later
  end
end
```

`mode :inline` runs the handler synchronously in the publisher's call stack. It shares the publisher's transaction – if the publisher is inside `transaction true` and the handler raises, the publisher's transaction rolls back. Handler exceptions propagate to the publisher – broken handlers stay visible.

`mode :async` dispatches via ActiveJob, and the handler runs in its own execution context. When the publish happens inside an open database transaction, the job is enqueued only after the outermost transaction commits – and dropped if it rolls back – so async handlers never race ahead of uncommitted data and never run for events whose transaction was undone (the event store row rolls back with it). With no open transaction the job enqueues immediately. Deferral requires Rails 7.2+ with ActiveRecord; otherwise enqueue is always immediate. Declaring `mode :async` when ActiveJob is not loaded raises `LoadError` at class load.

`retries` applies only to async handlers. Declaring `retries` on an `inline` handler raises `ArgumentError` at declaration time.

Mode is inherited from the parent handler class – a subclass can override:

```ruby
class AuditBase < Dex::Event::Handler
  mode :async
  retries 3
end

class PaymentAudit < AuditBase
  on Payment::Received
  # inherits async + retries 3
end

class FastAudit < AuditBase
  on Admin::Action
  mode :inline                    # overrides parent; retries irrelevant
end
```

Project-wide default:

```ruby
# config/initializers/dex.rb
Dex.configure do |c|
  c.event_handler_mode = :async   # default: :inline
end
```

Resolution order (highest priority wins): block override (see below) > explicit DSL on the handler class > mode inherited from parent > `Dex.configuration.event_handler_mode` > `:inline`.

### Block-scoped override

For bulk operations – backfills, data migrations, one-shot admin scripts – you sometimes want every handler for every event published in a block to run in a single uniform mode, regardless of what each handler declared. `Dex::Event.with_handler_mode` overrides the declared mode inside the block:

```ruby
Dex::Event.with_handler_mode(:inline) do
  Order.find_each do |order|
    Order::Repriced.publish(order_id: order.id, new_total: recalc(order))
  end
end
```

Inside the block, every handler – whether it declared `inline` or `async` – runs in the overridden mode. The block restores the previous setting on exit (also on exception).

Use sparingly. The override bypasses handler-author decisions: forcing an `async + retries 3` handler to run inline skips the retry config and couples failures to the caller. Reserve it for operator-driven bulk work where you accept those trade-offs.

Nested calls work the way you'd expect – the inner block wins, the outer value restores afterwards:

```ruby
Dex::Event.with_handler_mode(:inline) do
  # ...
  Dex::Event.with_handler_mode(:async) do
    # everything here enqueues, regardless of declared mode
  end
  # back to :inline
end
```

[Suppression](./publishing#what-happens-on-publish) still takes precedence – a suppressed event is skipped before the override is consulted.

## Retries

Configure automatic retries for transient failures. `retries` is async-only:

```ruby
class ProcessOrderPayment < Dex::Event::Handler
  on Order::Paid
  mode :async
  retries 3                                           # exponential backoff
  retries 3, wait: 10                                 # fixed 10s delay
  retries 3, wait: ->(attempt) { attempt * 5 }        # custom delay

  def perform
    PaymentGateway.process(event.order_id)
  end
end
```

| Wait option | Behavior |
|---|---|
| *(none)* | Exponential: 1s, 2s, 4s, ... |
| `wait: 10` | Fixed 10s between retries |
| `wait: ->(n) { n * 5 }` | Custom: 5s, 10s, 15s, ... |

When retries are exhausted, the exception propagates to the job framework.

Each retry is scheduled as a fresh job, so the queue backend records a retried attempt as a *successful* run – error trackers hooked into job failures never see it. The `:handler_retrying` [instrumentation notification](/tooling/instrumentation) is the failure signal for retried attempts; it carries the handler class, event id, attempt number, computed delay, and the exception. The final attempt raises normally, so exhausted retries do reach the backend's failure hooks.

## Callbacks

Handlers support the same `before`, `after`, and `around` callbacks as operations:

```ruby
class ProcessOrderPayment < Dex::Event::Handler
  on Order::Paid

  before :log_start
  after :log_end

  def perform
    PaymentGateway.charge(event.order_id, event.amount)
  end

  private

  def log_start
    Rails.logger.info("Payment processing: #{event.order_id}")
  end

  def log_end
    Rails.logger.info("Payment processed: #{event.order_id}")
  end
end
```

`around` callbacks receive a continuation:

```ruby
around ->(cont) {
  Instrumentation.measure("payment") { cont.call }
}
```

Callbacks are inherited – child handlers run parent callbacks first, then their own.

## Transactions

Handlers can opt into database transactions with the `transaction` DSL. Transactions are **disabled by default** on handlers (unlike operations where they're on by default).

```ruby
class FulfillOrder < Dex::Event::Handler
  on Order::Placed
  transaction

  def perform
    order = Order.find(event.order_id)
    order.update!(status: "fulfilled")
    Shipment.create!(order: order)

    after_commit { Shipment::Ship.new(order_id: order.id).async.call }
  end
end
```

`after_commit` defers the block until the transaction commits. If the handler raises an exception, the transaction rolls back and deferred blocks are discarded.

Without `transaction`, `after_commit` blocks still defer until the handler pipeline completes, then fire in order.

## Custom pipeline

Handlers have the same `use` DSL as operations for adding custom layers:

```ruby
class Monitored < Dex::Event::Handler
  use MetricsLayer, as: :metrics

  def perform
    # wrapped by MetricsLayer#call
  end
end
```

The default handler pipeline is `[:transaction, :callback]`.

## Loading handlers

Handlers must be loaded for `on` to register subscriptions. In Rails with Zeitwerk:

```ruby
# config/initializers/events.rb
Rails.application.config.to_prepare do
  Dex::Event::Bus.clear!
  Rails.autoloaders.main.eager_load_dir(
    Rails.root.join("app/event_handlers")
  )
end
```

`eager_load_dir` loads through Zeitwerk so subscriptions survive code reloading. Don't `require` the files instead – `require` no-ops on the second `to_prepare` run, leaving the bus empty after the first reload in development.

## Manual subscription

You can also subscribe/unsubscribe programmatically:

```ruby
Dex::Event::Bus.subscribe(Order::Placed, NotifyWarehouse)
Dex::Event::Bus.unsubscribe(Order::Placed, NotifyWarehouse)
```

Subscriptions are idempotent — duplicate calls are harmless.
