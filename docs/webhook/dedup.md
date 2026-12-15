---
description: "Dex::Webhook uses a delivery key to recognize duplicates. Configure a store, recover interrupted work and set retention periods."
---

# Delivery deduplication

If a sender misses your response, the same request may arrive again. Give Dex a stable identifier that stays the same across attempts.

## Choosing a delivery key

Declare `dedup` on the endpoint. Use the provider's delivery ID, or `dedup false` to process each request independently.

```ruby
class StripeWebhook < Dex::Webhook
  dedup { payload["id"] }   # the provider's delivery id (Stripe's evt_...)
end

class Acme::UsageReported < Dex::Webhook
  dedup false
end
```

A blank or missing key produces `:malformed` (422). Dex combines the key with `source` and hashes the pair with SHA-256. The store keeps the original provider ID in `external_id` for lookups.

## The WebhookDelivery store

Both `dedup { ... }` and `mode :async` require a store. The [generator](/webhook/#quick-start) creates an Active Record or Mongoid model and configures it for you.

```ruby
Dex.configure do |config|
  config.webhook_store = WebhookDelivery
end
```

## Concurrent requests

Dex tries to claim the delivery in one database operation. The claim reserves the work for a limited time, called a lease. The default lease is 300 seconds. A shared scheduler renews it during long jobs.

| Existing claim | What happens |
| --- | --- |
| Completed or discarded | Return 200 `:duplicate` and skip `perform`. |
| Still active | Return 503 `:concurrent` with `Retry-After`. |
| Expired | Take over the work and issue a new `whc_` token. |

The store checks the token before recording a result. If the original worker resumes after a takeover, its update is ignored and Dex emits `:webhook_fenced`. A provider redelivery that takes over refreshes the snapshot and retry budget. Internal recovery keeps the attempt count.

## Crash windows and recovery

Schedule `recover` to pick up expired leases and due retries. It enqueues background work again, reruns inline work and marks exhausted failures `abandoned`. Use `prune` to remove old records.

```ruby
Dex::Webhook.recover   # => { reenqueued:, rerun:, abandoned:, skipped: }
Dex::Webhook.prune     # => { completed:, abandoned: }
```

Both methods are available as Rake tasks.

```bash
rake dex:webhooks:recover
rake dex:webhooks:prune
```

## Retention

By default, Dex keeps completed and discarded rows for 30 days and abandoned rows for 90 days. Once a row is gone, the same key can run again. Choose a retention period that covers the sender's retry window.

```ruby
Dex.configure do |config|
  config.webhook_store = WebhookDelivery            # default: nil
  config.webhook_lease = 300                        # seconds
  config.webhook_completed_retention = 30 * 86_400  # seconds
  config.webhook_abandoned_retention = 90 * 86_400  # seconds
end
```

## Repeated effects

A worker may commit an order update and exit before it records completion. A later attempt can call `perform` again. Make the underlying operation safe to repeat, for example by checking a unique payment ID.

```ruby
def perform
  order = Order.find_by(stripe_charge_id: charge_id)
  Order::MarkPaid.new(order: order).call!   # itself idempotent
end
```

See the [idempotency recipe](/operation/recipes/idempotency).
