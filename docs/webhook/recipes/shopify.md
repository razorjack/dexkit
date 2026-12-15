---
description: "Dex::Webhook Shopify example – verify the Base64 digest, route by topic and deduplicate by webhook ID."
---

# Shopify

Compare `X-Shopify-Hmac-Sha256` with the Base64 encoding of the binary HMAC-SHA256 digest of the raw body. Use `X-Shopify-Topic` for routing and `X-Shopify-Webhook-Id` for [deduplication](/webhook/dedup).

Shopify may remove a subscription after repeated failures. If the handler takes too long to respond, consider [async delivery](/webhook/async).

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

Shopify sends `total_price` as a JSON string. Dex [converts](/webhook/props#coercion) `"149.99"` to a `BigDecimal` when it extracts the prop.

## A raw fixture

For this synthetic fixture, set `shopify_webhook_secret` to `dexkit_recipe` in the test environment only. Save the body without a trailing newline.

`test/fixtures/webhooks/shopify/order_created.raw`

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
