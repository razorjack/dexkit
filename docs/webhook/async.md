---
description: "Dex::Webhook stores an incoming delivery before it enqueues work. Configure the queue, retry schedule, worker identity and recovery."
---

# Background processing

Use `mode :async` for work that can finish after the provider receives a response. Configure a [delivery store](/webhook/dedup#the-webhookdelivery-store) and Active Job. If the sender needs a response calculated in `perform`, use an [inline handler](/webhook/dispositions) instead.

```ruby
class Stripe::ChargeSucceeded < StripeWebhook
  on "charge.succeeded"
  mode :async, queue: "webhooks"
  retries 3

  prop :charge_id, String, at: "data.object.id"

  def perform
    order = Order.find_by(stripe_charge_id: charge_id)
    Order::MarkPaid.new(order: order).call!
  end
end
```

## Queue and retries

Set the queue on the handler, its provider class or `Dex.configuration.webhook_queue`. The closest declaration wins. Only async handlers accept `retries`.

- `retries 3` schedules three retries after 1, 2 and 4 seconds.
- `retries 3, wait: 10` waits ten seconds each time.
- `retries 3, wait: ->(attempt) { attempt * 5 }` waits 5, 10 and 15 seconds.

## When the provider receives 202

The receiver verifies the request, parses the payload, selects the handler and validates its fields. [Invalid requests and duplicates](/webhook/receiving) have their own responses.

For a new delivery, Dex saves the claim and a snapshot in one write. It returns 202 only after enqueue succeeds. If enqueue fails, the provider gets 500 and the saved claim remains available for [recovery](/webhook/dedup#crash-windows-and-recovery). Schedule recovery even if the provider retries. It also covers jobs lost after acknowledgement.

## What the worker reads

The job contains a delivery key and claim token. If another worker has taken over, the stale job stops. The snapshot contains the parsed payload, route, delivery metadata, selected headers, actor identifiers and trace.

The worker extracts the props again using the current class. A deployment that changes required fields can therefore affect queued deliveries. Keep older payloads in your [tests](/webhook/testing) when changing a contract.

## Identity restoration

By default, the worker constructs `{ type: "webhook", id: source.to_s }` from the class configuration. A custom `actor` requires `Dex.configuration.principal_loader`. The loader must return a principal whose type and ID match the saved values.

```ruby
class ShopifyWebhook < Dex::Webhook
  actor { Shop.find_by!(domain: headers["X-Shopify-Shop-Domain"]) }
end

Dex.configure do |config|
  config.principal_loader = ->(descriptor) do
    Shop.find_by(id: descriptor[:id]) if descriptor[:type] == "shop"
  end
end
```

A missing loader for a custom actor is a configuration error. If the worker cannot find the principal or the identifiers differ, Dex discards the delivery as unauthorized. A loader exception can be retried.

## Tracking retries

Dex records the attempt count and `next_retry_at` and extends the lease through the wait. Redelivery during that interval gets `:concurrent`. Each scheduled retry is a new job, so subscribe to `:webhook_retrying` to see intermediate failures.

```ruby
Dex::Instrumentation.subscribe(:webhook_retrying) do |_name, payload|
  # payload: class:, delivery_key:, attempt_number:, delay:, code:, error:
end
```

After the last attempt Dex marks the claim failed and propagates an unhandled exception to the job backend. If the backend retries the original job, its old token no longer permits another run. Recovery can mark exhausted failures as abandoned.

[Webhook notifications](/tooling/instrumentation#webhook-events) include the attempt number on worker completion. A declared failure may have no exception.

## Configuration

```ruby
Dex.configure do |config|
  config.webhook_store = WebhookDelivery   # required for mode :async
  config.webhook_queue = "webhooks"        # global default queue
  config.principal_loader = ->(descriptor) do
    Shop.find_by(id: descriptor[:id])
  end
end
```
