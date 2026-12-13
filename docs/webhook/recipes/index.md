---
description: "Dex::Webhook recipes – copy-ready provider bases with real signature verification for Stripe, GitHub, Shopify, Slack, and Twilio."
---

# Recipes

dexkit deliberately ships [no built-in signature schemes](/webhook/verification#why-no-built-in-signature-schemes) – the verify block owns the wiring, the provider gem owns the crypto. These recipes are the wiring: a complete, copy-ready provider base per provider, a sample webhook class, a raw fixture, and a verifier test.

Copy the base into `app/webhooks/`, adjust the credentials lookup to your setup, and go. Each recipe uses the provider's documented signature scheme as of this writing – when a provider revs its scheme, your verify block is one greppable place to update.

## Available recipes

- [Stripe](/webhook/recipes/stripe) – `Stripe-Signature` via the stripe gem's verifier
- [GitHub](/webhook/recipes/github) – `X-Hub-Signature-256` HMAC, `secure_compare`
- [Shopify](/webhook/recipes/shopify) – Base64 HMAC in `X-Shopify-Hmac-Sha256`
- [Slack](/webhook/recipes/slack) – v0 signing with a staleness window, plus the `url_verification` handshake
- [Twilio](/webhook/recipes/twilio) – form-encoded bodies, URL-inclusive signatures, and why `external_url` exists

## Redelivery behavior varies

The [status table](/webhook/receiving#status-http-rendering) is Dex's classification with default rendering – what a provider *does* with a 500 differs wildly, and each recipe notes it:

| Provider | On non-2xx |
|---|---|
| Stripe | retries with backoff for up to 3 days |
| GitHub | **does not auto-retry** – redeliver manually from the webhook UI |
| Shopify | retries 8 times over ~4 hours, then may remove the subscription |
| Slack | retries 3 times, honors `X-Slack-No-Retry: 1` |
| Twilio | retry behavior is configurable per webhook |

`fail!` is only as good as the provider's redelivery (or your own [`retries`](/webhook/async) in async mode) – for GitHub especially, prefer `mode :async` with `retries` over leaning on redelivery.

## Capturing fixtures

CI runs each page's verifier tests against its [raw fixture](/webhook/testing#raw-fixtures). The tests use synthetic messages, test-only credentials, a fresh `Dex::Webhook::Store::Memory` per test and a test queue. Stripe and Twilio use their provider gems. The tests run offline and supply local stand-ins for application models and operations.

When adapting a fixture, save the header lines, a blank line and the exact body bytes. Sign the new body with a test-only key and freeze time for timestamped examples. Keep production credentials and customer data out of fixtures.
