---
description: "Dex::Webhook deduplication – the leased, fenced claim protocol on the WebhookDelivery store, plus recovery, pruning, and retention."
---

# Delivery Deduplication

Providers deliver at-least-once – duplicates are documented behavior, and a *when*, not an *if*. Stripe retries for days; Shopify retries eight times; a network blip mid-response redelivers immediately. Deduplication is the most important delivery guarantee a webhook endpoint has, which is why dexkit refuses to let it be silently absent.

## The required stance

Every endpoint owner must declare a dedup stance, like `verify`:

```ruby
class StripeWebhook < Dex::Webhook
  dedup { payload["id"] }   # the provider's delivery id (Stripe's evt_...)
end

class Acme::UsageReported < Dex::Webhook
  dedup false               # explicit, greppable opt-out
end
```

The block is evaluated on the [request contract](/webhook/verification#the-request-contract). A nil or blank dedup key is `:malformed` – never a shared `""` key silently collapsing all deliveries into one. `dedup { }` requires a configured `webhook_store` and raises at mount otherwise, pointing at the generator.

## The WebhookDelivery store

Dedup is backed by a single store model – one row per delivery – configured via:

```ruby
Dex.configure do |config|
  config.webhook_store = WebhookDelivery
end
```

`bin/rails generate dex:webhook <provider>` creates the migration and model on its first run (ActiveRecord or Mongoid, detected from your app). The store protocol ships with a conformance suite, and both adapters prove the same races and transitions against it – claim atomicity, lease takeover, fencing – so the guarantees on this page hold identically on either ORM.

The claim key is a bounded SHA-256 digest of `source` plus the dedup value (provider IDs are unbounded foreign strings). The raw provider delivery ID is stored alongside in `external_id` for lookups and support.

## The claim protocol

"Check then insert" cannot survive concurrent deliveries or crashes, and a claim without an expiry strands deliveries forever when a worker dies holding one. So dedup is a protocol of **leased, fenced claims**:

```text
claim (atomic, unique on key; issues claim_token + lease_until)
  → processing (lease renewed while working / awaiting a retry)
      → completed | discarded | failed (reclaimable) → abandoned
  expired lease → atomic takeover (fresh whc_ token; old token fenced)
```

- **Claim** is an atomic unique insert-or-takeover. Winning it issues a `whc_...` fencing token and a lease (`lease_until = now + Dex.configuration.webhook_lease`, default 300 seconds).
- **A key already `completed` or `discarded`** is a duplicate – answered 200, status `:duplicate`, and `perform` never runs.
- **A live lease** means another delivery of the same key is in flight right now – answered 503 with a `Retry-After` header, status `:concurrent`. "Temporarily busy, come back" is the instruction, not 409's "resource conflict".
- **An expired lease** is taken over atomically with a fresh fencing token. Every terminal transition (`complete`, `discard`, `fail`) is compare-and-swap on the caller's token – a stalled worker waking up after a takeover cannot overwrite the new owner's outcome. Its transition is dropped and instrumented as [`:webhook_fenced`](/webhook/receiving#instrumentation).
- **A provider redelivery** that takes over an expired claim resets the attempt budget and refreshes the snapshot – a redelivery is a fresh delivery. Internal takeover by `recover` preserves attempts.

## Crash windows and recovery

A persisted-but-abandoned delivery – a crash between claim and enqueue, a job lost after the 202, a worker death mid-run – is only durable if something re-drives it:

```ruby
Dex::Webhook.recover   # => { reenqueued:, rerun:, abandoned:, skipped: }
Dex::Webhook.prune     # => { completed:, abandoned: }
```

`recover` is idempotent: it scans expired leases and failed rows with a due retry, re-enqueues async deliveries, re-runs inline ones, and marks failures past their retry budget `abandoned`. Scheduling policy is deliberately yours – cron it every minute, wire it to your supervisor, or run it after deploys.

`prune` deletes terminal rows past retention: `completed`/`discarded` after `Dex.configuration.webhook_completed_retention` (default 30 days), `abandoned` after `webhook_abandoned_retention` (default 90 days). Failures that will never be redelivered must not accumulate forever – but must not vanish before someone can look at them either.

Both ship as rake tasks:

```bash
rake dex:webhooks:recover
rake dex:webhooks:prune
```

## Configuration

```ruby
Dex.configure do |config|
  config.webhook_store = WebhookDelivery            # default: nil
  config.webhook_lease = 300                        # seconds
  config.webhook_completed_retention = 30 * 86_400  # seconds
  config.webhook_abandoned_retention = 90 * 86_400  # seconds
end
```

## What dedup is not

Delivery deduplication is **not** exactly-once side effects. A fenced-out worker may already have committed its side effects before losing the claim; a crash after `perform` but before the terminal transition means the next claim runs `perform` again. No delivery store can close that window – only your operations can.

The honest contract: dedup removes the common case (provider redeliveries of an already-handled delivery); idempotent operations close the window dedup cannot. The canonical `perform` delegates to operations built for at-least-once execution – the [idempotency recipe](/operation/recipes/idempotency) exists for exactly this:

```ruby
def perform
  order = Order.find_by(stripe_charge_id: charge_id)
  Order::MarkPaid.new(order: order).call!   # itself idempotent
end
```

## What's next

- [Async](/webhook/async) – the claim doubles as the durability outbox for `mode :async`
- [Dispositions](/webhook/dispositions) – how `discard!`/`fail!` land on the claim
- [Idempotency recipe](/operation/recipes/idempotency) – run-once operations behind the webhook
- [Overview](/webhook/) – the full picture
