---
description: "Dex::Webhook dispositions – discard! vs fail!, the tagged halt channel, rescue_from, reply! handshakes, and the trusted execution pipeline."
---

# Dispositions

Inside `perform`, a webhook declares each delivery's fate explicitly. Retryability is orthogonal to the business/infrastructure distinction – `:payments_degraded` is a business condition that succeeds on redelivery – so it gets its own verb pair, declared and typo-checked, never inferred:

```ruby
class Stripe::ChargeRefunded < StripeWebhook
  on "charge.refunded"

  prop :charge_id, String, at: "data.object.id"

  discard :already_refunded, "Order was already refunded"   # terminal
  failure :payments_degraded                                # retryable

  def perform
    order = Order.find_by(stripe_charge_id: charge_id)
    discard!(:already_refunded) if order.refunded?   # done forever → 200
    fail!(:payments_degraded) if PaymentApi.down?    # try later   → 500
    Order::Refund.new(order: order).call!
  end
end
```

## discard! and fail!

- **`discard!(code)`** – terminal: we understood the delivery and never want it redelivered. The code is recorded on the receipt and the claim, and the provider is answered 200.
- **`fail!(code, message = nil)`** – a declared retryable failure: answered 500 so the provider's redelivery machinery (or the webhook's own [`retries`](/webhook/async)) can save you. The claim records the attempt. Declared with `failure :code` at the class level.

A trailing String on the `failure` declaration sets a default message for that one code (a message takes exactly one code). Calling `discard!` or `fail!` with an undeclared code raises `ArgumentError` naming the declared codes – typos surface immediately, not in production triage.

::: tip A deliberate divergence from Operation's error!
On `Dex::Operation`, `error!` is the *terminal* business failure. On a webhook the retry semantics are the opposite, so the verb is different on purpose: `discard!` is the terminal acknowledgment ("never send this again", 200), and `fail!` is the *retryable* one (500 → the provider redelivers; async → the retry budget). A shared `error!` with opposite retry meaning across two primitives would invite endless redelivery loops, so webhooks name it `fail!` / `failure` to match the receipt status `:failed`, the claim status `"failed"`, and the `:webhook_failed` instrumentation.
:::

## The tagged halt channel

Dispositions travel on their own channel, tagged with the webhook instance that threw them – not on the ordinary `Dex::Error` path. That matters because `perform` calls operations, and two boundary rules follow:

**An escaped `Dex::Error` from a nested `call!` is always an unexpected failure** – 500, claim `failed`, never a webhook disposition. `fail!(:payments_degraded)` from the webhook and a `Dex::Error(:payments_degraded)` escaping `Order::Refund.call!` can never be confused, so the receiver never classifies the wrong one as a declared retry.

**A returned `Dex::Err` is rejected prescriptively.** This would ack a failed payment as handled:

```ruby
def perform = Order::MarkPaid.new(order: order).call   # rejected
# => ArgumentError: Stripe::ChargeSucceeded#perform returned a Dex::Err
#    (code :card_declined) - an ignored failed result would be acked as
#    handled and the delivery lost. Use call! so failures propagate, or
#    handle the result explicitly (fail!/discard!).
```

A money-losing footgun, refused at the boundary. Use `call!`, or pattern-match the result and choose a disposition yourself.

## rescue_from feeds the channel

`rescue_from` has the same registration and matching rules as [Operation](/operation/errors#rescue_from), but a matched exception feeds the tagged channel as a declared `fail!` disposition instead of raising `Dex::Error` – the receipt is `:failed` with the code, no captured exception:

```ruby
class StripeWebhook < Dex::Webhook
  rescue_from Net::OpenTimeout, Net::ReadTimeout, as: :upstream_timeout
end
```

Codes mapped via `rescue_from ... as:` count as declared `fail!` codes.

## Dex::NotAuthorized is terminal

When a downstream [authorized operation](/operation/authorization) denies, the delivery is recorded as `:unauthorized` (code `"unauthorized"` on the claim) and acknowledged 200. Denial is a decision – redelivery does not change policy. If you want denials visible on provider dashboards, render a 403 via [`respond`](/webhook/receiving#respond-provider-tunable-rendering) – accepting that providers treat non-2xx as retryable. The claim stays terminal either way, so retries land as duplicates.

## reply! – inline handshakes

Some protocols require a response body – Slack's URL verification is the canonical case:

```ruby
class Slack::UrlVerification < SlackWebhook
  on "url_verification"

  prop :challenge, String

  def perform
    reply!(json: { challenge: challenge })   # body set, implies handled/200
  end
end
```

`reply!(json:)` or `reply!(body:, content_type:)` – exactly one of `json:`/`body:`; `content_type:` only applies to `body:` (`json:` is always `application/json`). `reply!` is **inline-only**: in `mode :async` the response already went out at 202 before the worker ran, so calling it raises prescriptively. Handshake webhooks are `mode :inline`.

## The trusted execution pipeline

The boundary phases are fixed and executor-owned – nothing to remove, reorder, shadow, or wrap:

```text
fixed receiver:    read → verify → parse → route → extract →
                   claim/snapshot → enqueue-or-execute
trusted execution: [ disposition → transaction → rescue → callback ] →
                   perform
fixed finalization: complete/discard/fail claim (fenced) → respond →
                   instrument
```

What wraps `perform` is a real dexkit pipeline:

- **`transaction` – default `false`.** This is Handler's default, not Operation's: the canonical `perform` delegates to operations that own their own transactions. `transaction true` opts in – then `discard!` and `fail!` roll the webhook-level transaction back, while `reply!` and normal completion commit.
- **`before` / `after` / `around`** – the same callback DSL as Operation and Handler. `after` callbacks are skipped on `discard!` and `fail!` dispositions.
- **`use CustomLayer, as: :name`** – custom layers go here and only here, never around the fixed phases.

Claim completion happens in fixed finalization, after the entire trusted pipeline – a layer never observes a delivery already marked completed, and a crash anywhere in trusted execution reliably lands the claim in `failed`.

## after_commit

Available exactly as in Operation and Handler: with `transaction true`, blocks defer until the webhook-level transaction commits. With the default `transaction false`, they defer until any ambient transaction commits, or run right after a successful `perform` when there is none:

```ruby
def perform
  order = Order.find_by(stripe_charge_id: charge_id)
  Order::MarkPaid.new(order: order).call!
  after_commit { Order::Paid.publish(order_id: order.id) }
end
```

## What's next

- [Deduplication](/webhook/dedup) – how dispositions land on the delivery claim
- [Receiving](/webhook/receiving) – how each disposition renders on the wire
- [Async](/webhook/async) – `fail!` and `retries` on the worker
- [Overview](/webhook/) – the full picture
