---
description: "Dex::Webhook Stripe recipe – provider base with Stripe-Signature verification, event routing, dedup on evt_ ids, and a verifier test."
---

# Stripe

The canonical integration. Stripe signs the raw body with the `Stripe-Signature` header (timestamped HMAC, tolerance window included), routes on `payload["type"]`, and carries a unique `evt_...` delivery id – everything the envelope DSL wants, in the obvious places. The stripe gem ships the verifier.

Stripe retries failed deliveries with backoff for up to 3 days, so `fail!` genuinely means "try later".

## The provider base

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
# config/routes.rb
post "webhooks/stripe", to: StripeWebhook.endpoint
```

`verify_header` returns `true` on success and raises on a bad signature – the rescue converts "checked and wrong" into `false` (401), while anything unexpected (a nil secret, an SDK change) propagates and is classified as a [verifier failure](/webhook/verification#the-result-contract-is-strictly-boolean), 500, so Stripe redelivers.

## A webhook class

```ruby
# app/webhooks/stripe/charge_succeeded.rb
class Stripe::ChargeSucceeded < StripeWebhook
  description "Stripe confirmed a charge was collected"

  on "charge.succeeded"

  prop :charge_id, String, at: "data.object.id"
  prop :amount, Integer, at: "data.object.amount"

  discard :unknown_order, "No order references this charge"

  def perform
    order = Order.find_by(stripe_charge_id: charge_id)
    discard!(:unknown_order) unless order
    Order::MarkPaid.new(order: order).call!
  end
end
```

## A raw fixture

Copy a delivery from the Stripe dashboard (Developers → Webhooks → a delivery attempt) into `test/fixtures/webhooks/stripe/charge_succeeded.raw`:

```text
POST /webhooks/stripe HTTP/1.1
Host: app.example.com
Content-Type: application/json
Stripe-Signature: t=1492774577,v1=5257a869e7ecebeda32affa62cdca3fa51cad7e77a0e56ff536d0ce8e108d8bd

{"id":"evt_1","type":"charge.succeeded","data":{"object":{"id":"ch_9","amount":4999}}}
```

The signature is computed over the exact body bytes, so the fixture must be byte-exact – which is precisely what raw fixtures preserve. Use your test-mode signing secret.

## The verifier test

```ruby
class StripeWebhookTest < Minitest::Test
  include Dex::Webhook::TestHelpers

  testing Stripe::ChargeSucceeded

  def test_signature_actually_verifies
    receipt = deliver_webhook(fixture_request("stripe/charge_succeeded.raw"))
    assert_handled receipt
  end

  def test_tampered_body_is_rejected
    fixture = fixture_request("stripe/charge_succeeded.raw")
    receipt = deliver_webhook(
      body: fixture.body.sub("4999", "1"),
      headers: fixture.headers
    )
    assert_rejected receipt
  end
end
```

Everyday extraction and `perform` tests use [`deliver_verified`](/webhook/testing#the-two-delivery-helpers) – no signatures needed.

## What's next

- [Recipes overview](/webhook/recipes/) – all providers and their redelivery behavior
- [Verification](/webhook/verification) – the contract this verify block satisfies
- [Deduplication](/webhook/dedup) – what `dedup { payload["id"] }` buys you
