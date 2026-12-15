---
description: "Dex::Webhook examples for Stripe, GitHub, Shopify, Slack and Twilio include signature verification and tests with signed fixtures."
---

# Recipes

Each example includes a provider class, a route, a handler and a test. Put the classes in `app/webhooks/` and adjust the credentials lookup and model calls for your application. Check the provider's signing requirements when adapting the [verification block](/webhook/verification).

## Available recipes

- [Stripe](/webhook/recipes/stripe) – `Stripe-Signature` via the stripe gem's verifier
- [GitHub](/webhook/recipes/github) – `X-Hub-Signature-256` HMAC, `secure_compare`
- [Shopify](/webhook/recipes/shopify) – Base64 HMAC in `X-Shopify-Hmac-Sha256`
- [Slack](/webhook/recipes/slack) – v0 signing with a staleness window, plus the `url_verification` handshake
- [Twilio](/webhook/recipes/twilio) – form-encoded bodies, URL-inclusive signatures, and why `external_url` exists

## Redelivery behavior varies

A [failed delivery](/webhook/receiving#status-http-rendering) returns HTTP 500 by default. Check the retry policy for your subscription before relying on redelivery.

| Provider | On non-2xx |
|---|---|
| Stripe | retries with backoff for up to 3 days |
| GitHub | **does not auto-retry** – redeliver manually from the webhook UI |
| Shopify | retries 8 times over ~4 hours, then may remove the subscription |
| Slack | retries 3 times, honors `X-Slack-No-Retry: 1` |
| Twilio | retry behavior is configurable per webhook |

For providers that don't retry automatically, use [async delivery](/webhook/async) with `retries` to handle temporary failures in your own queue.

## Capturing fixtures

CI runs each page's verifier tests against its [raw fixture](/webhook/testing#raw-fixtures). The tests use synthetic messages, test-only credentials, a fresh `Dex::Webhook::Store::Memory` per test and a test queue. Stripe and Twilio use their provider gems. The tests run offline and supply local stand-ins for application models and operations.

When adapting a fixture, save the header lines, a blank line and the exact body bytes. Sign the new body with a test-only key and freeze time for timestamped examples. Keep production credentials and customer data out of fixtures.
