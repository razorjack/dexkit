---
description: "Dex::Webhook accepts Rack requests and returns a receipt. Mount an endpoint, customize the HTTP response and trace deliveries."
---

# Receiving webhooks

## Mounting

Mount the provider class as a Rack endpoint in `config/routes.rb`.

```ruby
# config/routes.rb
post "webhooks/stripe", to: StripeWebhook.endpoint
post "webhooks/github", to: GithubWebhook.endpoint
```

Dex checks `source`, `verify` and `dedup` when you mount the endpoint. A `dedup` block or `mode :async` also requires a configured `webhook_store`. For a provider with several handlers, mount the dispatcher. Dex rejects a class that declares `on` as an endpoint.

## receive and receive! in a controller

If you need controller callbacks, pass the request to the provider class yourself.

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

Both methods accept a Rack environment hash or a request that responds to `env`.

- `receive(request)` returns a receipt. If processing raises an exception that Dex catches, the receipt includes the exception.

- `receive!(request)` records the same outcome, then raises the captured exception so middleware can report it.

## Dex::Webhook::Receipt

The receipt is frozen. Use its fields to render the response or check the result in a test.

| Field | Content |
|---|---|
| `status` | one of the statuses below |
| `code` | the `discard!`/`fail!` code, when one was declared |
| `http_status` | the resolved HTTP status for this outcome |
| `webhook_class`, `execution_id`, `delivery_id` | identification (`execution_id` is `wh_...`) |
| `response_headers`, `response_body` | what `respond`/`reply!` decided (defaults: empty body) |
| `exception` | Exception captured during processing or response rendering, if any |

Each status has a predicate. For example, `receipt.handled?` checks for `:handled`.

## Default HTTP responses {#status-http-rendering}

The provider decides [whether to retry](/webhook/recipes/). Override the defaults with `respond`.

| Status | Meaning | Default |
|---|---|---:|
| `:handled` | `perform` completed (inline) | 200 |
| `:duplicate` | Dex already finished this delivery and skips `perform` | 200 |
| `:unmatched` | route value matches no class | 200 |
| `:discarded` | `discard!` marks the delivery complete | 200 |
| `:unauthorized` | `Dex::NotAuthorized` downstream – terminal decision | 200 |
| `:accepted` | Dex stored the delivery and confirmed enqueue | 202 |
| `:rejected` | verification returned `false` | 401 |
| `:oversized` | body over `webhook_max_body_size` | 413 |
| `:malformed` | invalid body, route, delivery key or prop | 422 |
| `:concurrent` | another worker holds the lease | 503 + `Retry-After` |
| `:failed` | `fail!`, exception, verifier bug, store outage | 500 |

The default response body is empty. Error codes remain on the receipt.

## Where to declare each option

Dex verifies and routes a request before it knows which handler will run. Declare those options on the endpoint class. Dex rejects them on a handler that declares `on`.

| Group | Resolved from | DSLs |
|---|---|---|
| Envelope | the endpoint owner, before routing | `source`, `verify`, `parses`, `route`, `dedup`, `unmatched`, `external_url` |
| Event | the matched target | `on`, `prop ... at:`, `discard` / `failure`, `actor`, `mode`, `queue`, `retries`, `respond` |

A handler can override the default `actor` from its provider class.

## Routing details

- If `route` returns a blank string or anything other than a string, Dex reports `:malformed`.

- A valid string with no matching handler gives `:unmatched` and HTTP 200. Set `unmatched :error` on the dispatcher to return 422.

- Each [handler](/webhook/#class-roles) must declare a unique `on` value. Mark intermediate classes `abstract`. Dex rejects duplicate values and names both classes.

## Custom responses

Dex calls `respond` with the frozen receipt and a response builder, including when processing fails.

```ruby
class SlackWebhook < Dex::Webhook
  respond do |receipt, response|
    response.header "X-Slack-No-Retry", "1" if receipt.status == :discarded
  end
end
```

The builder supports four methods.

- `response.status(code)` – Integer HTTP status (reads with no argument)
- `response.header(name, value)` – String name and value
- `response.body(str)` – String body (reads with no argument)
- `response.json(hash)` – sets the body to JSON and the Content-Type header

If `respond` raises, Dex returns HTTP 500 and records the exception on the receipt. The delivery keeps its original status and claim.

## Instrumentation

Subscribe to these events through [`Dex::Instrumentation`](/tooling/instrumentation).

| Event | When | Payload |
|---|---|---|
| `:webhook_received` | entry, before verification | `source:`, `class:`, `execution_id:`, `trace_id:` |
| `:webhook_finished` | every inline outcome and every async worker run | `status:`, `code:`, `duration_ms:`, `source:`, `route:`, `class:`, `execution_id:`, `delivery_id:`, `trace_id:`, reduced `actor:` (worker runs add `attempt:`) |
| `:webhook_failed` | any terminal failure | `exception:` (nil for a declared `fail!` with no exception) plus the finished payload |
| `:webhook_retrying` | async retry scheduled | `class:`, `delivery_key:`, `attempt_number:`, `delay:`, `code:`, `error:` |
| `:webhook_fenced` | a stale owner's transition was dropped | `key:`, `webhook_class:`, `intended_status:` |
| `:webhook_recovered` | once per `recover` | `reenqueued:`, `rerun:`, `abandoned:`, `skipped:` |
| `:webhook_pruned` | once per `prune` | `completed:`, `abandoned:` |

`:webhook_received` includes the current `trace_id`. If a delivery ends before Dex starts the webhook trace, `:webhook_finished` uses that same ID. This can happen when the request is too large or verification fails.

Notifications omit the body, headers, payload and props. The actor is a `{type, id}` pair. Check how your logger handles exceptions, which may contain request data.

## Tracing

After verification, Dex records the actor and adds a `Frame::External` with `kind: "webhook"` and the `wh_...` execution ID. An operation called by the webhook appears in the same trace.

```text
webhook:stripe > Stripe::ChargeSucceeded [webhook] > Order::MarkPaid(op_3kPm8N)
```

`webhook:stripe` is the default actor (`{type: "webhook", id: "stripe"}`) rendered by the actor frame. See [Tracing](/operation/tracing) for the trace stack itself.

See [verification](/webhook/verification), [dispositions](/webhook/dispositions) and [deduplication](/webhook/dedup) for the conditions behind each status. [Testing](/webhook/testing) covers receipt assertions.
