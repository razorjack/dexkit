---
description: "Dex::Webhook receives provider requests in Rails. Set up verification, route event types to handlers and recognize duplicate deliveries."
---

# Dex::Webhook

A payment provider can send many kinds of notifications to one URL. Define a webhook class for the provider and a subclass for each event you handle. For example, Stripe signs each request the same way, but a successful charge needs different handling from a refund.

## Quick start

Generate the provider class, route and first verifier test.

```bash
bin/rails generate dex:webhook stripe
```

On the first run, the generator also creates the `WebhookDelivery` store and a Rails initializer. Apply the migration for Active Record. Complete the generated `verify` block and replace the fixture placeholder. The [provider recipes](/webhook/recipes/) include working tests.

## Receiving a charge

This endpoint uses the Stripe gem to [verify the signature](/webhook/verification). The `route` block selects the event type. The `dedup` block identifies repeated deliveries.

```ruby
# app/webhooks/stripe_webhook.rb
class StripeWebhook < Dex::Webhook
  source :stripe

  verify do
    Stripe::Webhook::Signature.verify_header(
      raw_body, headers["Stripe-Signature"],
      Rails.application.credentials.stripe_webhook_secret,
      tolerance: 300
    )
  rescue Stripe::SignatureVerificationError
    false
  end

  route { payload["type"] }
  dedup { payload["id"] }
end
```

Mount the provider class in Rails.

```ruby
# config/routes.rb
post "webhooks/stripe", to: StripeWebhook.endpoint
```

When the type matches `on`, Dex extracts the declared [fields](/webhook/props) and calls `perform`. Here the application has decided to acknowledge charges it cannot match to an order. If an order might arrive later, consider [retrying](/webhook/dispositions) instead.

```ruby
# app/webhooks/stripe/charge_succeeded.rb
class Stripe::ChargeSucceeded < StripeWebhook
  description "Stripe confirmed a charge was collected"

  on "charge.succeeded"

  prop :charge_id, String, at: "data.object.id"
  prop :amount, Integer, at: "data.object.amount"
  prop? :receipt_email, String, at: "data.object.receipt_email"

  discard :unknown_order, "No order references this charge"

  def perform
    order = Order.find_by(stripe_charge_id: charge_id)
    discard!(:unknown_order) unless order
    Order::MarkPaid.new(order: order).call!
  end
end
```

## Class roles

- Declare `route` on the **dispatcher** that receives requests. It selects a subclass to handle each delivery.
- Declare `on` on each **handler**. Subclasses must declare their own event types. A class cannot declare both `route` and `on` or nest a dispatcher under another dispatcher.
- Use `abstract` for an intermediate class that shares behavior between handlers. A subclass under a dispatcher without `on` or `abstract` fails routing validation.

For a single event type, declare `verify` directly on a class with no `route`, `on` or `abstract`. That class receives and handles the request.

```ruby
class Acme::UsageReported < Dex::Webhook
  source :acme
  verify do
    secure_compare(headers["X-Acme-Token"],
      Rails.application.credentials.acme_token)
  end
  dedup false

  prop :account_id, String
  prop :units, Integer, at: "usage.units"

  def perform = Billing::RecordUsage.new(account_id:, units:).call!
end
```

## Rails installation

The generated initializer loads the handlers when Rails boots and after code reloads.

```ruby
# config/initializers/webhooks.rb
Rails.application.config.to_prepare do
  Dex.configure { |config| config.webhook_store = WebhookDelivery }
  Dex::Webhook.reset_routing!
  Rails.autoloaders.main.eager_load_dir(Rails.root.join("app/webhooks"))
end
```

Referencing `StripeWebhook` in the routes file alone leaves the subclasses unloaded. In that case the dispatcher may report valid events as `:unmatched`. Routing validation checks for duplicate event types, missing handler declarations and missing principal loaders for custom async actors.

The store is required for [deduplication](/webhook/dedup) and [background processing](/webhook/async). Inline endpoints with `dedup false` can run without it.

## What's next

- [Receiving](/webhook/receiving) lists HTTP statuses and response options.
- [Testing](/webhook/testing) covers signed requests and handler assertions.
- [Contracts and export](/webhook/contracts) lists the fields your app reads.
