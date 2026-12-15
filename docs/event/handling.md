---
description: "Dex::Event::Handler subscribes to one or more events. Choose when the handler runs and how it handles retries and transactions."
---

# Handling Events

## Defining a handler

Declare the event with `on` and implement `perform`. Read the published event through `event`.

```ruby
class NotifyWarehouse < Dex::Event::Handler
  on Order::Placed

  def perform
    WarehouseApi.notify(event.order_id)
  end
end
```

## Multi-event handlers

A handler can subscribe to several event classes.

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

A subscription to a parent class includes events published by its subclasses.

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

To audit every event in your app, subscribe to the [base event class](./#app-base-classes).

## Execution mode

Choose the execution mode on each handler. The same event can trigger an inline write and a background job.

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

`mode :inline` runs on the publisher's call stack. Exceptions reach the publisher and can roll back an open transaction.

`mode :async` requires Active Job when the class loads. With Active Record on Rails 7.2+, Dex waits for the outermost transaction to commit before enqueueing. A rollback cancels the enqueue. Without an open transaction or without that Rails support, Dex enqueues immediately.

`retries` applies only to async handlers. Declaring `retries` on an `inline` handler raises `ArgumentError` at declaration time.

Subclasses can override the inherited mode.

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

Set a default for the application in an initializer.

```ruby
# config/initializers/dex.rb
Dex.configure do |c|
  c.event_handler_mode = :async   # default: :inline
end
```

Dex first checks for a block override, then the handler's declaration, its ancestors and the application default. The fallback is `:inline`.

### Block-scoped override

To finish a backfill before the script exits, run its handlers inline with `with_handler_mode`.

```ruby
Dex::Event.with_handler_mode(:inline) do
  Order.find_each do |order|
    Order::Repriced.publish(order_id: order.id, new_total: recalc(order))
  end
end
```

The override applies to every handler in the block. Forcing an async handler to run inline skips its retry settings and sends exceptions to the caller. Nested blocks use the innermost mode. Dex restores the previous mode on exit, even if the block raises.

```ruby
Dex::Event.with_handler_mode(:inline) do
  # ...
  Dex::Event.with_handler_mode(:async) do
    # everything here enqueues, regardless of declared mode
  end
  # back to :inline
end
```

[Suppressed events](./tracing#suppression) skip dispatch in either mode.

## Retries

Set `retries` on an async handler to retry temporary failures.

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

Each retry schedules a new job. The current attempt can appear successful to the queue because it scheduled the next one. Subscribe to [`:handler_retrying`](/tooling/instrumentation) for the handler class, event ID, attempt number, delay and exception. Once retries run out, the exception reaches the job backend.

## Callbacks

Use `before`, `after` and `around` to share behavior between handlers.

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

Call the continuation inside `around` to run the handler.

```ruby
around ->(cont) {
  Instrumentation.measure("payment") { cont.call }
}
```

Callbacks are inherited – child handlers run parent callbacks first, then their own.

## Transactions

A handler doesn't start a transaction by default. Declare `transaction` when its writes need to succeed or fail together.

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

Use `use` to add a [pipeline layer](/operation/pipeline).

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

See [handler loading](/event/#loading-handlers-in-rails) for the Rails initializer.

## Manual subscription

To change subscriptions at runtime, call the subscription methods directly.

```ruby
Dex::Event::Bus.subscribe(Order::Placed, NotifyWarehouse)
Dex::Event::Bus.unsubscribe(Order::Placed, NotifyWarehouse)
```

Subscribing the same handler twice registers it once.
