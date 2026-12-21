# dexkit

dexkit is an application layer for Rails. It provides base classes for operations, events, queries, forms, and webhooks. You declare inputs, results, and errors in Ruby, and dexkit checks them at runtime.

The same declarations work in controllers, background jobs, tests, JSON Schema exports, and AI tools. [Choose the classes you need](#choosing-a-class) and use each one independently.

[Documentation](https://dex.razorjack.net/) · [Design philosophy](https://dex.razorjack.net/guide/philosophy) · [Changelog](CHANGELOG.md)

## Installation

Run `bundle add dexkit` in your Rails app. dexkit requires Ruby 3.2 or newer. See the [installation guide](https://dex.razorjack.net/guide/installation) for optional features.

This README follows `master`. Minor releases may include breaking changes until 1.0.

## Cancelling an order

Customers can cancel an order while it's pending. We want to notify the warehouse only after the database commits the change.

```ruby
class Order::Cancelled < Dex::Event
  prop :order_id, Integer
end

class Order::Cancel < Dex::Operation
  prop :order, _Ref(Order, lock: true)

  success Order
  error :not_pending, "Only pending orders can be cancelled."

  def perform
    error!(:not_pending) unless order.status == "pending"

    order.update!(status: "cancelled")
    after_commit { Order::Cancelled.publish(order_id: order.id) }
    order
  end
end
```

With Active Record, operations run in a [transaction](https://dex.razorjack.net/operation/transactions) by default. `_Ref(Order, lock: true)` accepts an order or its ID and reloads the row under a lock before `perform` runs. If two requests try to cancel the same order, the second checks the status after the first releases the lock.

If the transaction rolls back, dexkit discards the `after_commit` block. This example needs a database that supports row locks and Rails 7.2 or newer for `after_commit`.

### Handling the result

A controller can use Ruby's pattern matching to handle both outcomes.

```ruby
def cancel
  order = current_customer.orders.find(params[:id])

  case Order::Cancel.call(order: order)
  in Dex::Ok[cancelled]
    redirect_to cancelled, notice: "Order cancelled."
  in Dex::Err(code: :not_pending, message:)
    redirect_to order, alert: message
  end
end
```

`success Order` tells dexkit to check that `perform` returns an order. `call` wraps that order in `Dex::Ok`. If the order has already shipped, `error!` stops the operation, rolls back its transaction, and gives the caller a `Dex::Err` with the declared code and message.

[`Order::Cancel.call!(order: order)`](https://dex.razorjack.net/operation/calling-convention) returns the order directly or raises `Dex::Error`. Use it in a job if you want a rejected cancellation to fail the job. Both methods let unexpected exceptions propagate.

The controller limits the lookup to the customer's orders. If several callers need the same access check, [declare it on the operation](https://dex.razorjack.net/operation/authorization). A denial raises `Dex::NotAuthorized` from both methods.

### Notifying the warehouse

An [event handler](https://dex.razorjack.net/event/handling) subscribes to `Order::Cancelled` and chooses how to run. This one uses Active Job so the customer doesn't have to wait for the warehouse API.

```ruby
class NotifyWarehouse < Dex::Event::Handler
  on Order::Cancelled
  mode :async
  retries 3

  def perform
    WarehouseApi.cancel(event.order_id)
  end
end
```

Handlers run inline by default. In Rails, [load the handler classes at boot and on reload](https://dex.razorjack.net/guide/installation#event-handler-loading) so their `on` declarations register.

### Testing the cancellation

With a shipped order in your Rails fixtures, you can check the error code and the stored status in the same test.

```ruby
require "test_helper"
require "dex/operation/test_helpers"

class CancelOrderTest < ActiveSupport::TestCase
  include Dex::Operation::TestHelpers
  testing Order::Cancel

  test "a shipped order stays shipped" do
    order = orders(:shipped)

    assert_err call_operation(order: order), :not_pending
    assert_equal "shipped", order.reload.status
  end
end
```

See the [operation test helpers](https://dex.razorjack.net/operation/testing) and [event assertions](https://dex.razorjack.net/event/testing).

## Choosing a class

| Task | Class |
| --- | --- |
| Cancel an order inside an Active Record transaction | [`Dex::Operation`](https://dex.razorjack.net/operation/) |
| Calculate a refund with the same `call` and `call!` conventions | [`Dex::Func`](https://dex.razorjack.net/func/) |
| Notify subscribers that an order was cancelled | [`Dex::Event`](https://dex.razorjack.net/event/) |
| Validate checkout fields and nested line items with Active Model | [`Dex::Form`](https://dex.razorjack.net/form/) |
| Filter and sort orders in Active Record or Mongoid | [`Dex::Query`](https://dex.razorjack.net/query/) |
| Verify a payment provider's request and handle duplicate deliveries | [`Dex::Webhook`](https://dex.razorjack.net/webhook/) (unreleased) |
| Choose which operations, queries, and fields an API client can access | [`Dex::Kiosk`](https://dex.razorjack.net/tooling/kiosk) |
| Make a kiosk's visible operations and queries available to RubyLLM | [`Dex::Tool`](https://dex.razorjack.net/tool/) |

## Guides for coding agents

On `master`, `bin/rails dex:guides` lists the [guides](https://dex.razorjack.net/tooling/llm-guides) in the installed gem with their paths and sizes. In 0.14.0, the same command writes files into your app.

If you're using `master`, copy this section into your app's root `AGENTS.md` or `CLAUDE.md` and remove the lines for patterns your app doesn't use.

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

[MIT](LICENSE.txt)
