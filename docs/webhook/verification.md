---
description: "Dex::Webhook verification – the required, strictly boolean airlock: verify blocks, the request contract, bounded body reads, and parsing."
---

# Verification

`verify` is the airlock. It runs before parsing, routing, dedup, and everything else – an unverified request never reaches any other part of the machinery.

```ruby
class StripeWebhook < Dex::Webhook
  source :stripe

  verify do
    Stripe::Webhook::Signature.verify_header(
      raw_body, headers["Stripe-Signature"],
      Rails.application.credentials.stripe_webhook_secret
    )
  rescue Stripe::SignatureVerificationError
    false
  end

  route { payload["type"] }
  dedup { payload["id"] }
end
```

Verification is **required**. A class owning an endpoint with no `verify` stance raises at mount time. Endpoints genuinely secured elsewhere – mTLS, private network, gateway-verified – opt out explicitly:

```ruby
verify false   # deliberate and greppable, like `transaction false`
```

`verify` belongs to the endpoint owner. Declaring it on a class under a
dispatcher raises – verification runs on the dispatcher's endpoint before
routing decides a target, so a leaf verifier could never run, and a
declaration the runtime silently ignored would be a security lie.

## The result contract is strictly boolean

The verify block must return exactly `true` or `false`. Each outcome means something different, and the distinctions are load-bearing:

| Verify block does | Meaning | Outcome |
|---|---|---:|
| returns `false` | "I checked the signature and it is wrong" | 401 `:rejected` |
| returns `true` | proceed | pipeline continues |
| returns anything else, including `nil` | verifier bug | 500 `:failed` |
| raises an exception | "I couldn't check" | 500 `:failed` |
| touches `payload` and parsing fails | broken body, not a broken verifier | 422 `:malformed` |

The non-boolean rule exists because a trailing expression accidentally returning `nil` must not quietly tell the provider "unauthorized". And a raised exception is a **failure, never a rejection**: a secrets-manager outage or an SDK change must not masquerade as "invalid signature" – the safe default answers 500 so the provider redelivers. "Checked and wrong" versus "couldn't check" is knowledge only the verifier author has, which is why known signature exceptions are rescued into `false` by your code, as the Stripe example shows.

On rejection, nothing leaks to the caller – the 401 carries an empty body. This is the one place dexkit errors are deliberately not prescriptive to the outside; they stay prescriptive in your logs and receipts.

## Object form

Anything responding to `call(request)` works, for reuse and isolated testing:

```ruby
class StripeVerifier
  def call(request)
    Stripe::Webhook::Signature.verify_header(
      request.raw_body,
      request.headers["Stripe-Signature"],
      Rails.application.credentials.stripe_webhook_secret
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

`verify`, `route`, `dedup`, `actor`, and `external_url` blocks are instance-evaluated on a small, precise request abstraction – not the Rack env. Their available surface is exactly:

| Method | Content |
|---|---|
| `raw_body` | The exact body bytes (frozen, binary encoding) – what signatures are computed over |
| `headers` | Case-insensitive access: `headers["Stripe-Signature"]`, `headers.key?(name)`, `headers.to_h` |
| `url` | The *externally visible* URL, resolved proxy-aware – what Twilio signs |
| `method` | HTTP method, uppercase String |
| `content_type` | The Content-Type header value |
| `query` | Query params as a String-keyed Hash, stdlib-parsed (no Rack) – for query-based verification challenges |
| `payload` | The lazily parsed body (per `parses`), a deep-frozen Hash |
| `secure_compare(a, b)` | Constant-time String comparison for token-style verification |

The wide surface is deliberate. Twilio signs the exact external URL plus the form parameters – a verify API exposing only body and headers could not express a correct Twilio verifier.

### Proxy-aware `url` and `external_url`

`url` resolves what the outside world sees: scheme from `X-Forwarded-Proto`, host from `X-Forwarded-Host` (falling back to `Host`), with engine mount prefixes included. For deployments where forwarding headers are wrong or absent, override the whole computation on the provider base:

```ruby
class TwilioWebhook < Dex::Webhook
  external_url { "https://app.example.com/webhooks/twilio" }
end
```

The block is evaluated on the request contract too, so `headers` and friends are available. See the [Twilio recipe](/webhook/recipes/twilio) for why this must be exactly right.

## Bounded body reads

Body reads are capped by `Dex.configuration.webhook_max_body_size` (default 1 MiB). A body over the limit is answered 413 `:oversized` before verification or parsing touch memory. The `Content-Length` header is used as nothing more than an early hint – it is never trusted; the receiver reads at most `limit + 1` bytes and checks what actually arrived.

```ruby
Dex.configure do |config|
  config.webhook_max_body_size = 5 * 1_048_576   # 5 MiB
end
```

## Parsing

`parses` declares how `payload` is produced from `raw_body`:

```ruby
parses :json    # the default; the document root must be a JSON object
parses :form    # Rack nested-param semantics (Twilio, Slack slash commands)
parses { |raw_body| JSON.parse(raw_body).last }   # custom
```

- Unparseable bodies and encoding failures are `:malformed` (422) – redelivery cannot fix a broken body.
- A JSON root that is not an object is `:malformed`, with a message prompting a wrapping parser. A **custom** parser returning a non-Hash is a failure (500) – that's a parser bug, not a bad delivery. Prop extraction addresses into a document root, so parsers must return a Hash.
- `parses :form` uses Rack's nested-param semantics (`Rack::Utils.parse_nested_query`), so `line_items[0][sku]=A1` nests the way Rails params do.
- Form bodies produce String values; those reach props through the same strict serialized-boundary coercion the rest of the library uses – `"4999"` becomes an `Integer` by the one shared mechanism, never by a webhook-specific interpretation. See [Typed Extraction](/webhook/props).

## Why no built-in signature schemes

dexkit deliberately ships zero cryptography. Every provider's scheme differs in tolerance windows, encoding, and versioned signatures, and most provider gems already ship a correct, maintained verifier. Owning those mechanics would mean owning their CVEs. The verify block owns the wiring; the provider gem owns the crypto. Copy-ready verify blocks for Stripe, GitHub, Shopify, Slack, and Twilio live in the [recipes](/webhook/recipes/).

## What's next

- [Typed Extraction](/webhook/props) – what happens to the verified, parsed payload
- [Receiving](/webhook/receiving) – how each verification outcome renders on the wire
- [Testing](/webhook/testing) – raw fixtures make real verifier tests possible
- [Recipes](/webhook/recipes/) – provider-specific verify blocks, ready to paste
- [Overview](/webhook/) – the full picture
