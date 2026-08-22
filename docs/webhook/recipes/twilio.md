---
description: "Dex::Webhook Twilio recipe – form-encoded bodies, URL-inclusive signature validation via twilio-ruby, and the external_url override."
---

# Twilio

Twilio is the odd one out twice over: it POSTs form-encoded bodies, and its signature covers the **exact external URL plus the form parameters** – not the raw body. That second point is exactly why the [request contract](/webhook/verification#the-request-contract) exposes a proxy-aware `url` and why the `external_url` override exists: if the URL your app computes differs by so much as a scheme or a port from what Twilio signed, every valid delivery verifies as false.

The twilio-ruby gem ships the validator.

## The provider base

```ruby
# app/webhooks/twilio_webhook.rb
class TwilioWebhook < Dex::Webhook
  source :twilio

  parses :form

  verify do
    validator = Twilio::Security::RequestValidator.new(
      Rails.application.credentials.twilio_auth_token
    )
    validator.validate(url, payload, headers["X-Twilio-Signature"])
  end

  route { payload["MessageStatus"] }
  dedup { headers["I-Twilio-Idempotency-Token"] }
end
```

```ruby
# config/routes.rb
post "webhooks/twilio", to: TwilioWebhook.endpoint
```

`url` resolves the externally visible URL from `X-Forwarded-Proto`/`X-Forwarded-Host`, mount prefix included. If your proxy chain mangles or omits those headers, pin it explicitly – Twilio recipes are only honest when this is exactly right:

```ruby
class TwilioWebhook < Dex::Webhook
  external_url { "https://app.example.com/webhooks/twilio" }
end
```

Dedup uses the `I-Twilio-Idempotency-Token` header, which Twilio sends on status callbacks. If your account's callbacks lack it, `payload["MessageSid"]` is the alternative – note that then a status *update* for the same message would count as a duplicate, so combine it with the status: `dedup { "#{payload["MessageSid"]}/#{payload["MessageStatus"]}" }`.

## A webhook class

The e-commerce app sends shipping notification SMS; Twilio calls back as the message moves through delivery:

```ruby
# app/webhooks/twilio/message_delivered.rb
class Twilio::MessageDelivered < TwilioWebhook
  description "Twilio delivered a shipping notification SMS"

  on "delivered"

  prop :message_sid, String, at: "MessageSid"

  discard :unknown_message, "No notification references this SID"

  def perform
    notification = ShipmentNotification.find_by(twilio_sid: message_sid)
    discard!(:unknown_message) unless notification
    Shipment::ConfirmNotified.new(notification: notification).call!
  end
end
```

Form bodies arrive as Strings on the wire; props coerce through the shared [scalar boundary table](/webhook/props#coercion) – an `Integer` prop happily accepts `"3"` from a form field.

## A raw fixture

`test/fixtures/webhooks/twilio/message_delivered.raw`:

```text
POST /webhooks/twilio HTTP/1.1
Host: app.example.com
Content-Type: application/x-www-form-urlencoded
X-Twilio-Signature: 0/KCTR6DLpKmkAf8muzZqo1nDgQ=
I-Twilio-Idempotency-Token: 7fa8c4d1-9204-4f5b-8b2a-1c07cd3f42e1

MessageSid=SM2xIfd0f0899bd7d84dbb9dcb43c94e0c&MessageStatus=delivered&To=%2B15558675310
```

The signature covers the URL, so the fixture's `Host` line must match what the verifier computes (or what `external_url` pins).

## The verifier test

```ruby
class TwilioWebhookTest < Minitest::Test
  include Dex::Webhook::TestHelpers

  testing Twilio::MessageDelivered

  def test_signature_actually_verifies
    receipt = deliver_webhook(fixture_request("twilio/message_delivered.raw"))
    assert_handled receipt
  end

  def test_wrong_url_is_rejected
    fixture = fixture_request("twilio/message_delivered.raw")
    receipt = deliver_webhook(
      body: fixture.body,
      headers: fixture.headers,
      url: "https://other.example.com/webhooks/twilio",
      content_type: "application/x-www-form-urlencoded"
    )
    assert_rejected receipt
  end
end
```

That second test is the Twilio-specific safety net: it proves the URL is part of what your verifier checks – the failure mode that bites Twilio integrations behind proxies.

## What's next

- [Recipes overview](/webhook/recipes/) – all providers and their redelivery behavior
- [Verification](/webhook/verification) – the proxy-aware `url` and `external_url`
- [Typed Extraction](/webhook/props) – form values through the scalar boundary
