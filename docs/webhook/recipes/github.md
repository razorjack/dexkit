---
description: "Dex::Webhook GitHub recipe – X-Hub-Signature-256 HMAC verification, header routing, delivery-id dedup, and the no-auto-retry caveat."
---

# GitHub

GitHub signs the raw body with HMAC-SHA256 in the `X-Hub-Signature-256` header (`"sha256=" + hexdigest`), routes on the `X-GitHub-Event` header rather than the payload, and carries a unique delivery id in `X-GitHub-Delivery`. No gem needed – OpenSSL and `secure_compare` cover it.

The big caveat: **GitHub does not auto-retry failed deliveries.** A 500 from `fail!` will not come back on its own – redelivery is a manual button in the webhook UI. Prefer `mode :async` with [`retries`](/webhook/async) so transient failures are your workers' problem, not a human's.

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

`secure_compare` is the [request contract's](/webhook/verification#the-request-contract) constant-time comparison – never compare signatures with `==`. The `.to_s` handles a missing header: comparing `""` against the expected digest is simply `false` (401), not a crash.

`persist_headers` allowlists the delivery id into `metadata.headers`, since routing and dedup headers are otherwise invisible to `perform` – handy for support tickets that quote a GitHub delivery GUID.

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

`test/fixtures/webhooks/github/push.raw`:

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

## What's next

- [Recipes overview](/webhook/recipes/) – all providers and their redelivery behavior
- [Async](/webhook/async) – why `retries` matters more when the provider won't redeliver
- [Typed Extraction](/webhook/props) – `persist_headers` and the metadata surface
