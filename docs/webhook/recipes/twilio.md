---
description: "Dex::Webhook Twilio example – validate the public URL and form fields with twilio-ruby."
---

# Twilio

For form submissions, Twilio signs the public URL and the form parameters. Pass both to the validator in `twilio-ruby`. A different scheme, host or port changes the signature.

## The provider base

<!-- recipe: provider -->
```ruby
# app/webhooks/twilio_webhook.rb
class TwilioWebhook < Dex::Webhook
  source :twilio

  parses :form

  verify do
    validator = Twilio::Security::RequestValidator.new(
      Rails.application.credentials.twilio_auth_token
    )
    validator.validate(url, payload, headers["X-Twilio-Signature"].to_s)
  end

  route { payload["MessageStatus"] }
  dedup { headers["I-Twilio-Idempotency-Token"] }
end
```

<!-- example: Rails route -->
```ruby
# config/routes.rb
post "webhooks/twilio", to: TwilioWebhook.endpoint
```

Dex uses the forwarded protocol and host and includes the mount prefix in `url`. If your proxy doesn't preserve the public URL, set [`external_url`](/webhook/verification) explicitly.

<!-- example: Optional URL override -->
```ruby
class TwilioWebhook < Dex::Webhook
  external_url { "https://app.example.com/webhooks/twilio" }
end
```

This example expects `I-Twilio-Idempotency-Token`. If your callbacks omit it, consider `dedup { "#{payload["MessageSid"]}/#{payload["MessageStatus"]}" }`. Using the message ID alone would suppress later status changes for the same message.

## A webhook class

The handler updates a shipping notification when Twilio reports the delivery status of an SMS.

<!-- recipe: handler -->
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

Form fields arrive as strings. Dex [converts](/webhook/props#coercion) values such as `"3"` to integers for `Integer` props.

## A raw fixture

For this synthetic fixture, set `twilio_auth_token` to `dexkit_recipe` in the test environment only. Save the body without a trailing newline.

`test/fixtures/webhooks/twilio/message_delivered.raw`

<!-- recipe: fixture -->
```text
POST /webhooks/twilio HTTP/1.1
Host: app.example.com
Content-Type: application/x-www-form-urlencoded
X-Twilio-Signature: JT3i4rKjlAb17i65eUA/9cR65GQ=
I-Twilio-Idempotency-Token: 7fa8c4d1-9204-4f5b-8b2a-1c07cd3f42e1

MessageSid=SM2xIfd0f0899bd7d84dbb9dcb43c94e0c&MessageStatus=delivered&To=%2B15558675310
```

Seed a shipment notification with the fixture's `MessageSid` as its `twilio_sid`. The signature covers the URL, so the fixture's `Host` line must match what the verifier computes (or what `external_url` pins).

## The verifier test

<!-- recipe: test -->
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

The second test changes the URL while keeping the body intact. It reproduces a signature mismatch caused by proxy configuration.
