---
description: "Dex::Webhook Stripe example – verify Stripe-Signature, route charge events and test timestamp expiry."
---

# Stripe

The Stripe gem verifies the timestamp and signature in `Stripe-Signature` against the raw body. Route on `payload["type"]` and use the Stripe event ID for [deduplication](/webhook/dedup).

## The provider base

<!-- recipe: provider -->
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

<!-- example: Rails route -->
```ruby
# config/routes.rb
post "webhooks/stripe", to: StripeWebhook.endpoint
```

`verify_header` raises on an invalid signature. Rescue the signature error and return `false` so Dex responds with 401. Unexpected exceptions count as [verification failures](/webhook/verification) and return 500.

## A webhook class

<!-- recipe: handler -->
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

For this synthetic fixture, set `stripe_webhook_secret` to `whsec_dexkit_recipe` in the test environment only. Save the body without a trailing newline.

`test/fixtures/webhooks/stripe/charge_succeeded.raw`

<!-- recipe: fixture -->
```text
POST /webhooks/stripe HTTP/1.1
Host: app.example.com
Content-Type: application/json
Stripe-Signature: t=1492774577,v1=857c65bf0b36c7d6d097c623b50e400070b9b862deccf725f67d480f0f2d8510

{"id":"evt_1","type":"charge.succeeded","data":{"object":{"id":"ch_9","amount":4999}}}
```

The verifier checks a five-minute tolerance. The first two tests freeze time at the fixture timestamp so only the body changes. Seed an order with `stripe_charge_id: "ch_9"` for the success case.

## The verifier test

<!-- recipe: test -->
```ruby
class StripeWebhookTest < Minitest::Test
  include Dex::Webhook::TestHelpers

  testing Stripe::ChargeSucceeded

  def test_signature_actually_verifies
    Time.stub :now, Time.at(1_492_774_577) do
      receipt = deliver_webhook(fixture_request("stripe/charge_succeeded.raw"))
      assert_handled receipt
    end
  end

  def test_tampered_body_is_rejected
    fixture = fixture_request("stripe/charge_succeeded.raw")
    Time.stub :now, Time.at(1_492_774_577) do
      receipt = deliver_webhook(
        body: fixture.body.sub("4999", "1"),
        headers: fixture.headers
      )
      assert_rejected receipt
    end
  end

  def test_old_delivery_is_rejected
    receipt = deliver_webhook(fixture_request("stripe/charge_succeeded.raw"))
    assert_rejected receipt
  end
end
```

For tests of extraction and `perform` alone, use [`deliver_verified`](/webhook/testing#the-two-delivery-helpers).
