---
description: "Dex::Webhook Github example – verify X-Hub-Signature-256 and route push events by header."
---

# GitHub

GitHub sends the event name in `X-GitHub-Event` and the delivery ID in `X-GitHub-Delivery`. The verifier computes an HMAC-SHA256 digest of the raw body and compares `sha256=` followed by the hex digest with `X-Hub-Signature-256`.

GitHub requires manual redelivery after a failed request. To retry processing automatically, configure [async delivery](/webhook/async) with `retries`.

## The provider base

<!-- recipe: provider -->
```ruby
# app/webhooks/github_webhook.rb
class GithubWebhook < Dex::Webhook
  source :github

  verify do
    expected = "sha256=" + OpenSSL::HMAC.hexdigest(
      "SHA256",
      Rails.application.credentials.github_webhook_secret,
      raw_body
    )
    secure_compare(headers["X-Hub-Signature-256"].to_s, expected)
  end

  route { headers["X-GitHub-Event"] }
  dedup { headers["X-GitHub-Delivery"] }

  persist_headers "X-GitHub-Delivery"
end
```

<!-- example: Rails route -->
```ruby
# config/routes.rb
post "webhooks/github", to: GithubWebhook.endpoint
```

`secure_compare` compares signatures in constant time. Calling `to_s` on a missing header yields an empty string, so verification returns false and Dex responds with 401.

`persist_headers` makes the delivery ID available in `metadata.headers`. Use it to match a support request with a GitHub delivery.

## A webhook class

<!-- recipe: handler -->
```ruby
# app/webhooks/github/push_received.rb
class Github::PushReceived < GithubWebhook
  description "A push landed on the storefront content repo"

  on "push"

  mode :async
  retries 3

  prop :ref, String
  prop :repo, String, at: "repository.full_name"

  discard :not_main, "Only pushes to main trigger a catalog sync"

  def perform
    discard!(:not_main) unless ref == "refs/heads/main"
    Catalog::Sync.new(repo: repo).call!
  end
end
```

## A raw fixture

For this synthetic fixture, set `github_webhook_secret` to `dexkit_recipe` in the test environment only. Save the body without a trailing newline.

`test/fixtures/webhooks/github/push.raw`

<!-- recipe: fixture -->
```text
POST /webhooks/github HTTP/1.1
Host: app.example.com
Content-Type: application/json
X-GitHub-Event: push
X-GitHub-Delivery: 72d3162e-cc78-11e3-81ab-4c9367dc0958
X-Hub-Signature-256: sha256=69d17e6d11bc278f9fec3b6c0afeb8e2b0498861e4e9cbd5459897c1cac3f854

{"ref":"refs/heads/main","repository":{"full_name":"acme/storefront-content"}}
```

## The verifier test

<!-- recipe: test -->
```ruby
class GithubWebhookTest < Minitest::Test
  include Dex::Webhook::TestHelpers
  include ActiveJob::TestHelper

  testing Github::PushReceived

  def test_signature_actually_verifies
    receipt = deliver_webhook(fixture_request("github/push.raw"))
    assert_accepted receipt
    assert_equal 1, perform_enqueued_jobs
    assert_duplicate deliver_webhook(fixture_request("github/push.raw"))
  end

  def test_missing_signature_is_rejected
    receipt = deliver_webhook(
      body: fixture_request("github/push.raw").body,
      headers: { "X-GitHub-Event" => "push" }
    )
    assert_rejected receipt
  end
end
```
