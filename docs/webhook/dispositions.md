---
description: "Dex::Webhook handlers can discard a delivery, request a retry or reply to a handshake. See how each choice affects the transaction and response."
---

# Delivery outcomes

A duplicate refund and a temporary payment outage both prevent a refund from running. Only the outage is likely to clear on a later attempt. Declare a `discard` code for the first case and a `failure` code for the second.

```ruby
class Stripe::ChargeRefunded < StripeWebhook
  on "charge.refunded"

  prop :charge_id, String, at: "data.object.id"

  discard :already_refunded, "Order was already refunded"   # terminal
  failure :payments_degraded                                # retryable

  def perform
    order = Order.find_by(stripe_charge_id: charge_id)
    discard!(:already_refunded) if order.refunded?
    fail!(:payments_degraded) if PaymentApi.down?
    Order::Refund.new(order: order).call!
  end
end
```

## discard! and fail!

| Call in `perform` | What Dex records | Default inline response |
| --- | --- | --- |
| Return normally | `:handled` | 200 |
| `discard!(:already_refunded)` | `:discarded`, with the reason | 200 |
| `fail!(:payments_degraded)` | `:failed`, eligible for retry | 500 |

Both methods stop execution. An undeclared code raises `ArgumentError`. You can supply a default message for a single `failure` code or pass one as the second argument to `fail!`.

For inline delivery, the provider decides whether to retry. For [async delivery](/webhook/async), the response has already gone out and the worker uses your `retries` setting.

## Calling an operation

Use `call!` if a business error should fail the delivery. Dex treats an escaping `Dex::Error` as an unexpected failure, even when the code matches a declared webhook failure. To decide which errors to discard, use `call` and handle the result explicitly.

Returning a `Dex::Err` directly from `perform` is an error. Otherwise the receiver could acknowledge a failed operation as handled.

```ruby
def perform = Order::MarkPaid.new(order: order).call   # rejected
# => ArgumentError: Stripe::ChargeSucceeded#perform returned a Dex::Err
#    (code :card_declined) - an ignored failed result would be acked as
#    handled and the delivery lost. Use call! so failures propagate, or
#    handle the result explicitly (fail!/discard!).
```

## Mapping exceptions

[`rescue_from`](/operation/errors#rescue_from) converts a matching exception to a declared webhook failure. The receipt contains the code and no captured exception. You can also use that code with `fail!`.

```ruby
class StripeWebhook < Dex::Webhook
  rescue_from Net::OpenTimeout, Net::ReadTimeout, as: :upstream_timeout
end
```

If an operation raises `Dex::NotAuthorized`, Dex records `:unauthorized`, discards the claim and responds with 200 by default. Changing the response with [`respond`](/webhook/receiving) leaves that decision in place. With deduplication enabled, redeliveries count as duplicates.

## Replying to a handshake

Slack expects its challenge back in the response. Use an inline handler for this request.

```ruby
class Slack::UrlVerification < SlackWebhook
  on "url_verification"

  prop :challenge, String

  def perform
    reply!(json: { challenge: challenge })   # body set, implies handled/200
  end
end
```

Pass exactly one of `json:` or `body:` to `reply!`. Only `body:` accepts `content_type:`. The JSON form sets `application/json`. Calling `reply!` in async mode raises.

## Transactions and callbacks

The receiver verifies, routes and extracts the request before the handler's layers run. Custom layers added with `use` wrap handler execution. Dex finishes the claim after the handler pipeline returns.

Transactions are off by default. With `transaction true`, `discard!` and `fail!` roll back the handler's writes and skip `after` callbacks. Normal completion and `reply!` commit. The same [callback forms](/operation/callbacks) are available as on operations.

## after_commit

`after_commit` waits for a successful commit, including an enclosing Active Record transaction on Rails 7.2+. Without a transaction, it runs after successful execution.

```ruby
def perform
  order = Order.find_by(stripe_charge_id: charge_id)
  Order::MarkPaid.new(order: order).call!
  after_commit { Order::Paid.publish(order_id: order.id) }
end
```
