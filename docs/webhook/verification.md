---
description: "Dex::Webhook verifies a request before routing it. Check signatures against the original body and distinguish rejection from a verifier failure."
---

# Verification

Define `verify` on the class you mount in Rails. Dex reads the request, checks its size and calls the verifier before routing it to a handler. A verifier on a routed subclass would run too late, so Dex rejects that declaration.

For Stripe, pass the original bytes and signature header to the Stripe gem. Parsing and re-encoding JSON can change those bytes.

```ruby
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

Every endpoint needs a verification declaration. Use `verify false` only if another component, such as a trusted gateway, already verifies the request.

## Verification results

Return `false` when the signature check fails. Rescue only the exceptions that mean the signature is invalid. If the verifier cannot run because a dependency is unavailable, let the exception reach Dex.

| Verifier result | Default response |
| --- | --- |
| `true` | Continue processing |
| `false` | 401 `:rejected` with an empty body |
| Any other value, including `nil` | 500 `:failed` |
| Unexpected exception | 500 `:failed` |
| Parsing fails while reading `payload` | 422 `:malformed` |

A provider may retry a 500. Check its redelivery policy before relying on retries.

## Reusing a verifier

An object that responds to `call(request)` can serve several endpoints. This example shows the verification part of the class.

```ruby
class StripeVerifier
  def call(request)
    Stripe::Webhook::Signature.verify_header(
      request.raw_body,
      request.headers["Stripe-Signature"],
      Rails.application.credentials.stripe_webhook_secret,
      tolerance: 300
    )
  rescue Stripe::SignatureVerificationError
    false
  end
end

class StripeWebhook < Dex::Webhook
  verify StripeVerifier.new
end
```

## The request contract

The blocks for `verify`, `route`, `dedup`, `actor` and `external_url` can read these request values.

| Method | Content |
|---|---|
| `raw_body` | The original request bytes as a frozen binary string |
| `headers` | Case-insensitive access: `headers["Stripe-Signature"]`, `headers.key?(name)`, `headers.to_h` |
| `url` | The public URL, including the forwarded host and scheme |
| `method` | HTTP method, uppercase String |
| `content_type` | The Content-Type header value |
| `query` | Query params as a String-keyed Hash, stdlib-parsed (no Rack) – for query-based verification challenges |
| `payload` | The lazily parsed body (per `parses`), a deep-frozen Hash |
| `secure_compare(a, b)` | Constant-time String comparison for token-style verification |

### The external URL

Dex uses the forwarded scheme and host, falls back to the request host and includes any mount prefix. If the URL seen by Rails differs from the one the provider signed, supply the public URL explicitly. See the [Twilio example](/webhook/recipes/twilio).

```ruby
class TwilioWebhook < Dex::Webhook
  external_url { "https://app.example.com/webhooks/twilio" }
end
```

## Body size

Dex reads at most one byte beyond `webhook_max_body_size` (1 MiB by default). It can reject a large `Content-Length` early and also checks the actual bytes read. Oversized requests get 413 before verification.

```ruby
Dex.configure do |config|
  config.webhook_max_body_size = 5 * 1_048_576   # 5 MiB
end
```

## Parsing

Dex parses the body on first access to `payload` or after verification. Pick one parser per endpoint.

```ruby
parses :json    # the default; the document root must be a JSON object
parses :form    # Rack nested-param semantics (Twilio, Slack slash commands)
parses { |raw_body| JSON.parse(raw_body).last }   # custom
```

The default JSON parser requires an object at the root. Invalid input or encoding produces 422. A custom parser must return a Hash. A different return type means the parser failed and produces 500.

`parses :form` uses Rack's nested parameter rules. The values start as strings. [Typed extraction](/webhook/props#coercion) converts them to the types you declare.

## Provider signatures

The [recipes](/webhook/recipes/) show how to use provider libraries or OpenSSL for individual signature formats. Include a [raw fixture](/webhook/testing#raw-fixtures) in your tests so you can check that the verifier uses the bytes the provider signed.
