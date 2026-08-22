---
description: "Dex::Webhook async mode – durable background execution with persist-then-ack, retries, identity restoration, and contract revalidation."
---

# Async

`mode :async` acks fast and works later – without losing deliveries in the gap. Providers time out slow endpoints; heavyweight `perform`s belong on a worker:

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

The `perform` surface is identical in `:inline` and `:async` mode – mode must not change the API a class is written against. `mode :async` requires a configured [`webhook_store`](/webhook/dedup#the-webhookdelivery-store), validated when routing loads.

## queue and retries

- `queue:` is settable per webhook class, per provider base, or globally via `Dex.configuration.webhook_queue`. Nearest declaration wins.
- `retries 3`, `retries 3, wait: 10`, or `retries 3, wait: ->(attempt) { attempt * 5 }`. Default backoff is exponential (1s, 2s, 4s, and so on). Retries are async-only – combining `retries` with `mode :inline` raises `ArgumentError`, because inline retryability belongs to the provider's redelivery machinery.

## Persist-then-ack

The 202 is a promise, so it comes last. Before answering `:accepted`, the receiver has:

1. verified, parsed, routed, and extracted + validated props;
2. **in one atomic store write**, claimed the delivery and persisted its immutable normalized snapshot;
3. confirmed the enqueue.

Any failure anywhere in that chain is a 500 – the provider still holds the delivery and will redeliver. An enqueue failure after the atomic claim+snapshot leaves the claim `processing`: the snapshot row *is* an outbox, and [`recover`](/webhook/dedup#crash-windows-and-recovery) re-enqueues it when the lease expires. The remaining crash windows – job lost after the 202, worker death mid-run – are exactly what `recover` re-drives. An outbox is only real if something scans it.

### The snapshot

The snapshot is the delivery, frozen at claim time: the parsed payload (normalized to JSON-safe form), the route value, delivery metadata, [allowlisted headers](/webhook/props#the-escape-hatch), the reduced actor descriptor, and the trace dump. It does **not** store the extracted props – the worker re-extracts them from the payload against the current contract, so persisting them would be per-row dead weight on high-volume tables.

## On the worker

The job carries the delivery key and claim token – never a live request.

- **Lease renewal first.** A fenced renewal means another owner took over; the job drops its work, instrumented as `:webhook_fenced`.
- **Props are re-extracted and revalidated from the snapshot payload against the CURRENT class contract.** A deploy may have changed the contract between enqueue and run – stale-shaped work fails loudly instead of running on yesterday's assumptions. The payload is the sole source of truth; no serialized props are stored to drift out of date.
- **The trace continues from the snapshot's dump** – the worker execution renders in the same trace as the original receive.
- **Every worker run emits `:webhook_finished`** (with the same value-blind shape as an inline delivery, plus `attempt:`), and a terminal failure also emits `:webhook_failed` – even when it is a declared `fail!` code with no exception (subscribers see `exception: nil`). See [instrumentation](/tooling/instrumentation#webhook-events).

## Identity restoration

Queued claims never become authority. Actor restoration follows the library's identity contract:

- **The default actor** – `{ type: "webhook", id: source }`, e.g. `webhook:stripe` – is reconstructed from trusted class configuration. The worker knows which class is running and reads `source` from it; nothing rode the queue, and no `principal_loader` is needed.
- **A custom actor block** produces a principal whose reduced `{type, id}` is restored through `Dex.configuration.principal_loader` on the worker:

```ruby
class ShopifyWebhook < Dex::Webhook
  actor { { type: :shop, id: headers["X-Shopify-Shop-Domain"] } }
end

Dex.configure do |config|
  config.principal_loader = ->(descriptor) do
    Shop.find_by(domain: descriptor[:id])
  end
end
```

Restoration fails **closed**: a missing loader, a nil loader result, or a type mismatch is a terminal denial – the claim is discarded with code `"unauthorized"`, because a principal that no longer resolves is a policy answer, not an infrastructure hiccup. A *raising* loader is the opposite: a retryable infrastructure failure. And to keep the failure out of the 3am pager entirely, a custom `actor` on an async webhook with no `principal_loader` configured raises at declaration or boot.

## Retries in practice

Each failed attempt records `attempts` and `next_retry_at` on the claim, and the lease is renewed through the retry window – so a provider redelivery arriving while a retry is pending answers `:concurrent` instead of double-running.

Retries are self-managed re-enqueues (the same pattern as `Dex::Event::Processor`): each retry looks like a fresh, successful job to the queue backend. Subscribe to [`:webhook_retrying`](/webhook/receiving#instrumentation) for intermediate failures – the queue dashboard will not show them:

```ruby
Dex::Instrumentation.subscribe(:webhook_retrying) do |_name, payload|
  # payload: class:, delivery_key:, attempt_number:, delay:, code:, error:
end
```

Exhausting the budget marks the claim `failed` and re-raises the final exception; `recover`/`prune` later mark it `abandoned`.

::: tip Adapters with their own retry policy
The final re-raise is deliberate, so your error tracker sees exhausted deliveries. If your queue backend also has its own retry policy (Sidekiq's default `retry`), it will re-run the raised job. That rerun is harmless: it carries the original claim token, which the first run already spent when it exchanged it for a worker-specific one via `acquire`, so the rerun finds its token gone and drops immediately. Expect a few ghost entries in the adapter's retry/dead sets – they do no work. Set the adapter's retries to 0 for the webhook job if you want them gone entirely; dexkit owns retries through the claim, not the adapter.
:::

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

## What's next

- [Deduplication](/webhook/dedup) – the claim protocol the async contract is built on
- [Receiving](/webhook/receiving) – `:accepted` and the rest of the receipt matrix
- [Testing](/webhook/testing) – `assert_accepted` and store-backed tests
- [Overview](/webhook/) – the full picture
