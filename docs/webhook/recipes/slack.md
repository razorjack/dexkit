---
description: "Dex::Webhook Slack example – verify timestamped Slack requests and answer the URL verification challenge."
---

# Slack

Slack signs `v0:{timestamp}:{raw_body}` with the signing secret. Compare the digest with `X-Slack-Signature` and check `X-Slack-Request-Timestamp` to limit how long a signed request remains valid.

Slack sends a challenge when you subscribe to the Events API. The provider class routes that request separately from event callbacks. Its [`respond` block](/webhook/receiving) sets `X-Slack-No-Retry: 1` on discarded requests.

## The provider base

<!-- recipe: provider -->
```ruby
# app/webhooks/slack_webhook.rb
class SlackWebhook < Dex::Webhook
  source :slack

  verify do
    timestamp = headers["X-Slack-Request-Timestamp"].to_i
    if (Time.now.to_i - timestamp).abs > 300
      false   # stale or missing timestamp: replay-window violation
    else
      expected = "v0=" + OpenSSL::HMAC.hexdigest(
        "SHA256",
        Rails.application.credentials.slack_signing_secret,
        "v0:#{timestamp}:#{raw_body}"
      )
      secure_compare(headers["X-Slack-Signature"].to_s, expected)
    end
  end

  # Events ride inside an event_callback envelope; the handshake and
  # other top-level messages route on their own type.
  route do
    if payload["type"] == "event_callback"
      payload.dig("event", "type")
    else
      payload["type"]
    end
  end

  # The url_verification handshake carries no event_id - fall back to
  # the challenge so the handshake doesn't classify as :malformed.
  dedup { payload["event_id"] || payload["challenge"] }

  respond do |receipt, response|
    response.header "X-Slack-No-Retry", "1" if receipt.status == :discarded
  end
end
```

<!-- example: Rails route -->
```ruby
# config/routes.rb
post "webhooks/slack", to: SlackWebhook.endpoint
```

A verification request has no `event_id`. Use the challenge as the [delivery key](/webhook/dedup) because a missing or blank key gives `:malformed`.

## The handshake class

Slack expects the challenge in the response body. Handle `url_verification` inline with [`reply!`](/webhook/dispositions). An async job cannot change the response.

<!-- recipe: handshake -->
```ruby
# app/webhooks/slack/url_verification.rb
class Slack::UrlVerification < SlackWebhook
  description "Slack's Events API subscription handshake"

  on "url_verification"

  prop :challenge, String

  def perform
    reply!(json: { challenge: challenge })
  end
end
```

## A webhook class

In this HR application, a manager approves a leave request by adding a check mark reaction to a message.

<!-- recipe: handler -->
```ruby
# app/webhooks/slack/reaction_added.rb
class Slack::ReactionAdded < SlackWebhook
  description "A user reacted to a message the app posted"

  on "reaction_added"

  prop :reaction, String, at: "event.reaction"
  prop :message_ts, String, at: "event.item.ts"

  discard :not_a_leave_request, "No leave request tracks this message"
  discard :not_an_approval, "Only white_check_mark approves"

  def perform
    discard!(:not_an_approval) unless reaction == "white_check_mark"

    request = LeaveRequest.find_by(slack_message_ts: message_ts)
    discard!(:not_a_leave_request) unless request

    Leave::Approve.new(leave_request: request).call!
  end
end
```

## A raw fixture

For this synthetic fixture, set `slack_signing_secret` to `dexkit_recipe` in the test environment only. Save the body without a trailing newline.

`test/fixtures/webhooks/slack/url_verification.raw`

<!-- recipe: fixture -->
```text
POST /webhooks/slack HTTP/1.1
Host: app.example.com
Content-Type: application/json
X-Slack-Request-Timestamp: 1531420618
X-Slack-Signature: v0=e1e6344cb7de602106899ac871c9406aafcb4eee4e1b8654abe99a1016face92

{"token":"Jhj5dZrVaK7ZwHHjRyZWjbDl","challenge":"3eZbrw1aBm2rZgRNFdxV2595E9CY3gmdALWMmHkvFXO7tYXAYM8P","type":"url_verification"}
```

Freeze time at the fixture timestamp to test the signature. Advance it beyond the allowed window to test expiry.

## The verifier test

<!-- recipe: test -->
```ruby
class SlackWebhookTest < Minitest::Test
  include Dex::Webhook::TestHelpers

  testing Slack::UrlVerification

  def test_handshake_echoes_the_challenge
    Time.stub :now, Time.at(1_531_420_618) do
      receipt = deliver_webhook(fixture_request("slack/url_verification.raw"))

      assert_handled receipt
      assert_includes receipt.response_body, "3eZbrw1aBm2rZgRNFdxV"
    end
  end

  def test_other_reactions_are_discarded
    receipt = deliver_verified(payload: {
      "type" => "event_callback", "event_id" => "e_1",
      "event" => {
        "type" => "reaction_added", "reaction" => "wave",
        "item" => { "ts" => "123.45" }
      }
    })
    assert_discarded receipt, :not_an_approval
    assert_equal "1", receipt.response_headers["X-Slack-No-Retry"]
  end

  def test_stale_timestamp_is_rejected
    receipt = deliver_webhook(fixture_request("slack/url_verification.raw"))
    assert_rejected receipt
  end
end
```
