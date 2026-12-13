---
description: "Dex::Webhook Slack recipe – v0 request signing with a staleness window, event routing, the url_verification handshake via reply!."
---

# Slack

Slack's v0 signing scheme HMACs a basestring of `v0:{timestamp}:{raw_body}` with your signing secret, delivered as `X-Slack-Signature`. The timestamp in `X-Slack-Request-Timestamp` must be checked for staleness – without the window, a captured request replays forever. Slack also has a wrinkle no other provider here has: the Events API wraps events in an envelope, and subscribing at all requires answering a `url_verification` handshake with the challenge echoed back.

Slack retries failed deliveries 3 times and honors an `X-Slack-No-Retry: 1` response header – which the `respond` block below sets on discards, so deliberately dropped events don't come back twice more.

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

The dedup fallback matters: a nil or blank dedup key is [`:malformed`](/webhook/dedup#the-required-stance) by design, and the handshake genuinely has no `event_id`. The challenge string is unique per verification attempt, so it makes an honest dedup key.

## The handshake class

`url_verification` must echo the challenge in the response body – exactly what [`reply!`](/webhook/dispositions#reply-inline-handshakes) is for. Handshake webhooks are `mode :inline` by necessity; `reply!` raises in async mode because the 202 already went out.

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

The HR app posts leave-request messages to Slack; a white-check-mark reaction from a manager approves the request:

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

`test/fixtures/webhooks/slack/url_verification.raw`:

<!-- recipe: fixture -->
```text
POST /webhooks/slack HTTP/1.1
Host: app.example.com
Content-Type: application/json
X-Slack-Request-Timestamp: 1531420618
X-Slack-Signature: v0=e1e6344cb7de602106899ac871c9406aafcb4eee4e1b8654abe99a1016face92

{"token":"Jhj5dZrVaK7ZwHHjRyZWjbDl","challenge":"3eZbrw1aBm2rZgRNFdxV2595E9CY3gmdALWMmHkvFXO7tYXAYM8P","type":"url_verification"}
```

Note: the staleness window means a committed fixture's timestamp is always stale – stub `Time.now` (or use your time-travel helper) around `deliver_webhook` in the verifier test, or regenerate the fixture's signature with a fresh timestamp.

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

## What's next

- [Recipes overview](/webhook/recipes/) – all providers and their redelivery behavior
- [Dispositions](/webhook/dispositions) – `reply!` and why it's inline-only
- [Receiving](/webhook/receiving) – the `respond` surface behind `X-Slack-No-Retry`
