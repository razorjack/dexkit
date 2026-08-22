---
description: "Dex::Webhook receiving – endpoints, receive/receive!, the Receipt value object, HTTP rendering, respond blocks, and instrumentation."
---

# Receiving

## Mounting

The provider base owns its endpoint – a frozen Rack callable – so mounting is one route line per provider:

```ruby
# config/routes.rb
post "webhooks/stripe", to: StripeWebhook.endpoint
post "webhooks/github", to: GithubWebhook.endpoint
```

`endpoint` validates the class at mount time: a `verify` stance, a `dedup` stance, and `source` are required; `dedup { }` and `mode :async` require a configured `webhook_store`. Mounting a routed leaf (a class with `on`) raises prescriptively – deliveries enter through the dispatcher.

## receive and receive! in a controller

For apps that want their controller in the loop:

```ruby
class WebhooksController < ActionController::API
  def stripe
    receipt = StripeWebhook.receive(request)
    receipt.response_headers.each do |name, value|
      response.set_header(name, value)
    end
    render plain: receipt.response_body, status: receipt.http_status
  end
end
```

`receive` accepts a Rack env Hash or anything responding to `#env` (`ActionDispatch::Request`, `Rack::Request`). Two forms, matching the library-wide convention:

- **`receive(request)`** – never raises. Every outcome, including captured exceptions, becomes a `Receipt` – a store outage or a receiver bug is captured, instrumented, and answered 500, never raised at the provider.
- **`receive!(request)`** – re-raises the captured exception after recording it, for callers whose middleware owns error tracking.

## Dex::Webhook::Receipt

A frozen value object carrying everything the wire answer and your tests need:

| Field | Content |
|---|---|
| `status` | one of the statuses below |
| `code` | the `discard!`/`fail!` code, when one was declared |
| `http_status` | the resolved HTTP status for this outcome |
| `webhook_class`, `execution_id`, `delivery_id` | identification (`execution_id` is `wh_...`) |
| `response_headers`, `response_body` | what `respond`/`reply!` decided (defaults: empty body) |
| `exception` | the captured exception, nil unless `:failed` |

Every status has a matching predicate: `handled?`, `accepted?`, `duplicate?`, `concurrent?`, `unmatched?`, `discarded?`, `rejected?`, `malformed?`, `oversized?`, `unauthorized?`, `failed?`.

## Status → HTTP rendering

These are Dex's outcome classifications with default rendering – not promises about provider behavior (Stripe retries for days, GitHub does not auto-retry at all). Rendering is provider-tunable via `respond`:

| Status | Meaning | Default |
|---|---|---:|
| `:handled` | `perform` completed (inline) | 200 |
| `:duplicate` | delivery key already terminal – `perform` never ran | 200 |
| `:unmatched` | route value matches no class | 200 |
| `:discarded` | `discard!` – terminal, never redeliver | 200 |
| `:unauthorized` | `Dex::NotAuthorized` downstream – terminal decision | 200 |
| `:accepted` | async: claimed, snapshotted, enqueue confirmed | 202 |
| `:rejected` | verification returned `false` | 401 |
| `:oversized` | body over `webhook_max_body_size` | 413 |
| `:malformed` | parse/route/dedup/extraction contract broken | 422 |
| `:concurrent` | live lease – the same delivery is in flight | 503 + `Retry-After` |
| `:failed` | `fail!`, exception, verifier bug, store outage | 500 |

Default response bodies are empty – internal codes are for your logs and receipts, not for whoever is POSTing at you.

## Envelope vs. event: where each DSL resolves

Two groups of declarations, resolved at two different times. The **envelope** is read from the endpoint owner (the dispatcher or single-webhook class) *before* routing picks a target; the **event** is read from the matched target, so a routed leaf can override it. Declaring an envelope-owner DSL on a routed leaf raises at load – it could never take effect there. This split is enforced, not just documented:

| Group | Resolved from | DSLs |
|---|---|---|
| Envelope | the endpoint owner, before routing | `source`, `verify`, `parses`, `route`, `dedup`, `unmatched`, `external_url` |
| Event | the matched target | `on`, `prop ... at:`, `discard` / `failure`, `actor`, `mode`, `queue`, `retries`, `respond` |

`actor` is a target-level declaration – a routed leaf may override the provider's default actor – even though it reads like envelope machinery.

## Routing details

- A `route` block returning nil, blank, or a non-String means the envelope contract is broken – `:malformed`, never "unmatched".
- A route value matching no class is **acked and ignored** by default – 200, status `:unmatched`. Providers add event types constantly, and you subscribe to more than you handle. Opt into strictness on the base with `unmatched :error`, which renders unknown events as 422.
- Duplicate `on` values under one dispatcher raise when routing loads, naming both classes. A class under a dispatcher declaring neither `on` nor `abstract` raises too – see [Class roles](/webhook/#class-roles).

## respond – provider-tunable rendering

`respond` runs in fixed finalization for **every** outcome, with the frozen receipt and a constrained response surface:

```ruby
class SlackWebhook < Dex::Webhook
  respond do |receipt, response|
    response.header "X-Slack-No-Retry", "1" if receipt.status == :discarded
  end
end
```

The surface is setters only, never the raw response object – header-safe by construction:

- `response.status(code)` – Integer HTTP status (reads with no argument)
- `response.header(name, value)` – String name and value
- `response.body(str)` – String body (reads with no argument)
- `response.json(hash)` – sets the body to JSON and the Content-Type header

A raising `respond` block is loud: the wire answer becomes a 500 with the exception captured on the receipt, while the delivery outcome – and its claim – stands.

## Instrumentation

Webhook lifecycle notifications flow through [`Dex::Instrumentation`](/tooling/instrumentation):

| Event | When | Payload |
|---|---|---|
| `:webhook_received` | entry, before verification | `source:`, `class:`, `execution_id:`, `trace_id:` |
| `:webhook_finished` | every inline outcome and every async worker run | `status:`, `code:`, `duration_ms:`, `source:`, `route:`, `class:`, `execution_id:`, `delivery_id:`, `trace_id:`, reduced `actor:` (worker runs add `attempt:`) |
| `:webhook_failed` | any terminal failure | `exception:` (nil for a declared `fail!` with no exception) plus the finished payload |
| `:webhook_retrying` | async retry scheduled | `class:`, `delivery_key:`, `attempt_number:`, `delay:`, `code:`, `error:` |
| `:webhook_fenced` | a stale owner's transition was dropped | `key:`, `webhook_class:`, `intended_status:` |
| `:webhook_recovered` | once per `recover` | `reenqueued:`, `rerun:`, `abandoned:`, `skipped:` |
| `:webhook_pruned` | once per `prune` | `completed:`, `abandoned:` |

The two notifications for one delivery always correlate: `:webhook_received` reports the ambient `trace_id`, and `:webhook_finished` falls back to it when a delivery ends before its own trace frame opens (early outcomes like `:oversized` or `:rejected`).

The payloads are **value-blind**: never the body, headers, payload, or props – safe to forward to logs and metrics pipelines as-is. `actor:` is the reduced `{type, id}`, never a live principal.

## Tracing

Verification passing installs the actor, which seeds the actor frame; the webhook pushes a `Frame::External` (`kind: "webhook"`) carrying the `wh_...` execution ID in structured frame data. A delivery that delegates to an operation renders as one trace:

```text
webhook:stripe > Stripe::ChargeSucceeded [webhook] > Order::MarkPaid(op_3kPm8N)
```

`webhook:stripe` is the default actor (`{type: "webhook", id: "stripe"}`) rendered by the actor frame. See [Tracing](/operation/tracing) for the trace stack itself.

## What's next

- [Verification](/webhook/verification) – what decides `:rejected` vs `:failed` vs `:malformed`
- [Dispositions](/webhook/dispositions) – what decides `:discarded` vs `:failed`, and `reply!`
- [Deduplication](/webhook/dedup) – what decides `:duplicate` and `:concurrent`
- [Testing](/webhook/testing) – asserting on receipts
- [Overview](/webhook/) – the full picture
