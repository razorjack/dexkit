---
description: "Dex::Webhook – the inbound machine boundary. Verified, deduplicated, typed translation of provider webhooks into operations and events."
---

# Dex::Webhook

The inbound machine boundary – verification, parsing, routing, delivery deduplication, and typed extraction for webhooks from Stripe, GitHub, Shopify, Slack, Twilio, and every other system that POSTs at your app.

## The problem

Every Rails app that integrates with a SaaS provider has a `WebhooksController`, and it is reliably the worst file in the codebase:

```ruby
class WebhooksController < ApplicationController
  skip_before_action :verify_authenticity_token

  def stripe
    payload = request.body.read
    sig = request.env["HTTP_STRIPE_SIGNATURE"]
    event = Stripe::Webhook.construct_event(
      payload, sig, ENV["STRIPE_SECRET"]
    )

    case event.type
    when "charge.succeeded"
      charge = event.data.object
      order = Order.find_by(stripe_charge_id: charge.id)
      order&.update!(status: "paid")   # nil-safe shrug
    when "charge.refunded"
      handle_refund(event)             # 40 more lines of this
    end
    head :ok
  rescue JSON::ParserError, Stripe::SignatureVerificationError
    head :bad_request
  end
end
```

Everything dexkit exists to prevent is concentrated here: untyped `dig` archaeology, verification tangled with dispatch, no dedup (providers redeliver – at-least-once is documented behavior), no per-event testability, and wrong HTTP semantics – a bug in one branch 500s forever, or worse, 200s and silently drops money events.

## The boundary translator

dexkit already has a pattern for human input crossing the boundary: [`Dex::Form`](/form/). `Dex::Webhook` is its machine sibling. A webhook payload is not one of your events – it's an untrusted foreign document in someone else's schema that must be verified, deduplicated, and *translated* before it may become anything internal. Events are trusted facts in your vocabulary; webhooks are claims in theirs.

| Boundary | Input from | Pattern |
|---|---|---|
| Human | Browser forms | `Dex::Form` |
| Machine | External systems | `Dex::Webhook` |

## The shape

Two levels, mirroring how apps already use dexkit base classes. A **provider base class** declares the envelope mechanics – verification, parsing, routing, dedup – identical across all of a provider's events. **Webhook classes** declare individual events: matching, typed extraction, handling.

```ruby
# app/webhooks/stripe_webhook.rb
class StripeWebhook < Dex::Webhook
  source :stripe

  verify do
    Stripe::Webhook::Signature.verify_header(
      raw_body, headers["Stripe-Signature"],
      Rails.application.credentials.stripe_webhook_secret
    )
  rescue Stripe::SignatureVerificationError
    false
  end

  route { payload["type"] }
  dedup { payload["id"] }
end
```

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

```ruby
# config/routes.rb – one line per provider; the base owns its endpoint
post "webhooks/stripe", to: StripeWebhook.endpoint
```

Reading the class top to bottom tells you what it is, which provider event it answers to, what it extracts (typed, with the path visible), which deliveries it deliberately drops, and what it does. A new hire – or an AI agent – learns the app's entire external surface by listing `app/webhooks/`.

Webhook classes are named for the provider's fact, past tense: `Stripe::ChargeSucceeded`, `Github::PushReceived`, `Twilio::MessageDelivered`. The grammatical rhyme with events (`Order::Placed`) is intentional – both are facts; one is foreign, one is ours.

## Class roles

A class's role comes from declarations it owns **locally**, never from inherited state:

- **`route` declared locally** – a dispatcher: it owns an endpoint, routes deliveries to its subclasses, and never handles anything itself.
- **`on` declared locally** – a concrete webhook class. `on` is not inherited: a subclass of a concrete webhook does not silently answer for its parent's events.
- **Both on one class raises `ArgumentError`** – no accidental hybrids. Nesting a dispatcher under another dispatcher is also rejected at declaration.
- **`abstract`** – a shared base under a dispatcher that neither dispatches nor handles. A class under a dispatcher declaring neither `on` nor `abstract` is an error, reported when routing loads – "I forgot `on`" must not look like "shared base".
- **None of `route`/`on`/`abstract`, but a `verify` of its own** – a single-webhook class. It owns an endpoint and matches every delivery on it, the zero-config path for providers with one payload shape:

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

## What you get

- **[Verification](/webhook/verification)** – a required, strictly boolean airlock in front of everything else
- **[Typed extraction](/webhook/props)** – `prop` with `at:` paths into the foreign document, Literal-validated
- **[Dispositions](/webhook/dispositions)** – `discard!` (terminal) vs `fail!` (retryable), declared and typo-checked
- **[Delivery dedup](/webhook/dedup)** – leased, fenced claims that survive crashes and concurrent redeliveries
- **[Durable async](/webhook/async)** – persist-then-ack: 202 only after the delivery is safely on disk and enqueued
- **[Receipts](/webhook/receiving)** – every outcome classified, rendered, and instrumented
- **[Test helpers](/webhook/testing)** – deliver payloads or raw fixtures, assert on receipts
- **[Contracts](/webhook/contracts)** – introspect and export every external event the app consumes
- **[Provider recipes](/webhook/recipes/)** – copy-ready verify blocks for Stripe, GitHub, Shopify, Slack, Twilio

## Quick start

The generator does the ceremony – store table, initializer, base class, route, and a first verifier test:

```bash
bin/rails generate dex:webhook stripe
```

The first run creates the `WebhookDelivery` migration + model and the webhooks initializer; every run creates `app/webhooks/stripe_webhook.rb` with a TODO verify block, adds the route line, and writes a verifier test with a raw fixture placeholder. Then fill in the verify block (the [recipes](/webhook/recipes/) have copy-ready ones) and add your first webhook class.

## Rails installation

The generated initializer handles configuration and reload safety:

```ruby
# config/initializers/webhooks.rb
Rails.application.config.to_prepare do
  Dex.configure { |config| config.webhook_store = WebhookDelivery }
  Dex::Webhook.reset_routing!
  Rails.autoloaders.main.eager_load_dir(Rails.root.join("app/webhooks"))
end
```

The eager load matters: referencing `StripeWebhook` in routes does not make Zeitwerk load the `Stripe::*` leaf classes. Without it, development would report valid deliveries as `:unmatched` after every code reload. `reset_routing!` rebuilds routing tables against the freshly loaded class set, and routing validation – duplicate `on` values, missing `on`/`abstract` under a dispatcher, async custom actors without a `principal_loader` – runs against that set, so misconfiguration fails at boot, not on a live delivery.

Inline webhooks with `dedup false` work with zero configuration. `dedup { }` and `mode :async` need the `webhook_store` – that's what the generator sets up.

## What's next

- [Verification](/webhook/verification) – the airlock, the request contract, and parsing
- [Typed Extraction](/webhook/props) – `prop` with `at:` paths, coercion, and the `_Ref` ban
- [Dispositions](/webhook/dispositions) – declaring each delivery's fate inside `perform`
- [Deduplication](/webhook/dedup) – the claim protocol, recovery, and retention
- [Async](/webhook/async) – durable background execution with persist-then-ack
- [Receiving](/webhook/receiving) – endpoints, receipts, response rendering, instrumentation
- [Testing](/webhook/testing) – delivery helpers, raw fixtures, receipt assertions
- [Contracts & Export](/webhook/contracts) – registry, `to_h`, JSON Schema
- [Recipes](/webhook/recipes/) – copy-ready provider integrations
