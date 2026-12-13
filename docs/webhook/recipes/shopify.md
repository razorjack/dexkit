---
description: "Dex::Webhook Shopify recipe – Base64 HMAC verification via X-Shopify-Hmac-Sha256, topic routing, and webhook-id dedup."
---

# Shopify

Shopify signs the raw body with HMAC-SHA256, Base64-encoded, in the `X-Shopify-Hmac-Sha256` header. The event topic rides in `X-Shopify-Topic`, and each delivery carries a unique `X-Shopify-Webhook-Id`. Note the encoding difference from GitHub: Base64 of the raw digest, not a hex string.

Shopify retries failed deliveries 8 times over roughly 4 hours – and then may remove the webhook subscription entirely, so persistent 500s are not a safe steady state. Keep `perform` fast (or `mode :async`) and let [dedup](/webhook/dedup) absorb the redeliveries.

## The provider base

<!-- recipe: provider -->
```ruby
# app/webhooks/shopify_webhook.rb
class ShopifyWebhook < Dex::Webhook
  source :shopify

  verify do
    digest = OpenSSL::HMAC.digest(
      "SHA256",
      Rails.application.credentials.shopify_webhook_secret,
      raw_body
    )
    secure_compare(
      headers["X-Shopify-Hmac-Sha256"].to_s,
      Base64.strict_encode64(digest)
    )
  end

  route { headers["X-Shopify-Topic"] }
  dedup { headers["X-Shopify-Webhook-Id"] }
end
```

<!-- example: Rails route -->
```ruby
# config/routes.rb
post "webhooks/shopify", to: ShopifyWebhook.endpoint
```

## A webhook class

<!-- recipe: handler -->
```ruby
# app/webhooks/shopify/order_created.rb
class Shopify::OrderCreated < ShopifyWebhook
  description "A new order was placed on the Shopify storefront"

  on "orders/create"

  prop :shopify_order_id, Integer, at: "id"
  prop :total_price, BigDecimal, at: "total_price"
  prop :email, String

  discard :already_imported, "Order was already imported"

  def perform
    if Order.exists?(shopify_order_id: shopify_order_id)
      discard!(:already_imported)
    end

    Order::Import.new(
      shopify_order_id: shopify_order_id,
      total: total_price,
      customer_email: email
    ).call!
  end
end
```

Shopify sends `total_price` as a JSON string (`"149.99"`) – the shared [scalar boundary coercion](/webhook/props#coercion) turns it into a `BigDecimal` without a custom `coerce:`.

## A raw fixture

For this synthetic fixture, set `shopify_webhook_secret` to `dexkit_recipe` in the test environment only. Save the body without a trailing newline.

`test/fixtures/webhooks/shopify/order_created.raw`:

<!-- recipe: fixture -->
```text
POST /webhooks/shopify HTTP/1.1
Host: app.example.com
Content-Type: application/json
X-Shopify-Topic: orders/create
X-Shopify-Webhook-Id: b54557e4-bdd9-4b37-8a5f-bf7d70bcd043
X-Shopify-Hmac-Sha256: 19VyzUaZThGQgNMic2v5sNY7X9/DThHbARQhxkxyxlI=

{"id":820982911946154508,"email":"jane@example.com","total_price":"149.99"}
```

## The verifier test

<!-- recipe: test -->
```ruby
class ShopifyWebhookTest < Minitest::Test
  include Dex::Webhook::TestHelpers

  testing Shopify::OrderCreated

  def test_signature_actually_verifies
    receipt = deliver_webhook(fixture_request("shopify/order_created.raw"))
    assert_handled receipt
  end

  def test_wrong_secret_is_rejected
    fixture = fixture_request("shopify/order_created.raw")
    headers = fixture.headers.merge(
      "X-Shopify-Hmac-Sha256" => Base64.strict_encode64("nope")
    )
    receipt = deliver_webhook(body: fixture.body, headers: headers)
    assert_rejected receipt
  end
end
```

## What's next

- [Recipes overview](/webhook/recipes/) – all providers and their redelivery behavior
- [Deduplication](/webhook/dedup) – absorbing Shopify's 8-attempt redelivery schedule
- [Typed Extraction](/webhook/props) – string-to-BigDecimal boundary coercion
