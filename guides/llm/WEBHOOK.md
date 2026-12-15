# Dex::Webhook

Use a [webhook](https://dex.razorjack.net/webhook/) to verify a provider request, select a handler and extract the fields the application uses. A provider with several event types can share one endpoint.

## Installation and routing

### Quick start

Generate the provider class, route and first verifier test.

```bash
bin/rails generate dex:webhook stripe
```

On the first run, the generator also creates the `WebhookDelivery` store and a Rails initializer. Apply the migration for Active Record. Complete the generated `verify` block and replace the fixture placeholder. The [provider recipes](https://dex.razorjack.net/webhook/recipes/) include working tests.

### Receiving a charge

This endpoint uses the Stripe gem to [verify the signature](https://dex.razorjack.net/webhook/verification). The `route` block selects the event type. The `dedup` block identifies repeated deliveries.

```ruby
# app/webhooks/stripe_webhook.rb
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

Mount the provider class in Rails.

```ruby
# config/routes.rb
post "webhooks/stripe", to: StripeWebhook.endpoint
```

When the type matches `on`, Dex extracts the declared [fields](https://dex.razorjack.net/webhook/props) and calls `perform`. Here the application has decided to acknowledge charges it cannot match to an order. If an order might arrive later, consider [retrying](https://dex.razorjack.net/webhook/dispositions) instead.

```ruby
# app/webhooks/stripe/charge_succeeded.rb
class Stripe::ChargeSucceeded < StripeWebhook
  description "Stripe confirmed a charge was collected"

  on "charge.succeeded"

  prop :charge_id, String, at: "data.object.id"
  prop :amount, Integer, at: "data.object.amount"
  prop? :receipt_email, String, at: "data.object.receipt_email"

  discard :unknown_order, "No order references this charge"

  def perform
    order = Order.find_by(stripe_charge_id: charge_id)
    discard!(:unknown_order) unless order
    Order::MarkPaid.new(order: order).call!
  end
end
```

### Class roles

- Declare `route` on the **dispatcher** that receives requests. It selects a subclass to handle each delivery.
- Declare `on` on each **handler**. Subclasses must declare their own event types. A class cannot declare both `route` and `on` or nest a dispatcher under another dispatcher.
- Use `abstract` for an intermediate class that shares behavior between handlers. A subclass under a dispatcher without `on` or `abstract` fails routing validation.

For a single event type, declare `verify` directly on a class with no `route`, `on` or `abstract`. That class receives and handles the request.

```ruby
class Acme::UsageReported < Dex::Webhook
  source :acme
  verify do
    secure_compare(headers["X-Acme-Token"],
      Rails.application.credentials.acme_token)
  end
  dedup false

  prop :account_id, String
  prop :units, Integer, at: "usage.units"

  def perform = Billing::RecordUsage.new(account_id:, units:).call!
end
```

### Rails installation

The generated initializer loads the handlers when Rails boots and after code reloads.

```ruby
# config/initializers/webhooks.rb
Rails.application.config.to_prepare do
  Dex.configure { |config| config.webhook_store = WebhookDelivery }
  Dex::Webhook.reset_routing!
  Rails.autoloaders.main.eager_load_dir(Rails.root.join("app/webhooks"))
end
```

Referencing `StripeWebhook` in the routes file alone leaves the subclasses unloaded. In that case the dispatcher may report valid events as `:unmatched`. Routing validation checks for duplicate event types, missing handler declarations and missing principal loaders for custom async actors.

The store is required for [deduplication](https://dex.razorjack.net/webhook/dedup) and [background processing](https://dex.razorjack.net/webhook/async). Inline endpoints with `dedup false` can run without it.

## Request processing

### Where to declare each option

Dex verifies and routes a request before it knows which handler will run. Declare those options on the endpoint class. Dex rejects them on a handler that declares `on`.

| Group | Resolved from | DSLs |
|---|---|---|
| Envelope | the endpoint owner, before routing | `source`, `verify`, `parses`, `route`, `dedup`, `unmatched`, `external_url` |
| Event | the matched target | `on`, `prop ... at:`, `discard` / `failure`, `actor`, `mode`, `queue`, `retries`, `respond` |

A handler can override the default `actor` from its provider class.

### Routing details

- If `route` returns a blank string or anything other than a string, Dex reports `:malformed`.

- A valid string with no matching handler gives `:unmatched` and HTTP 200. Set `unmatched :error` on the dispatcher to return 422.

- Each [handler](https://dex.razorjack.net/webhook/#class-roles) must declare a unique `on` value. Mark intermediate classes `abstract`. Dex rejects duplicate values and names both classes.

## Verification

Declare `verify` on the endpoint. Use `verify false` only if another component already verified the request.

Pass a block or a callable object, for example `verify StripeVerifier.new` where the object implements `call(request)`.

### Verification results

Return `false` when the signature check fails. Rescue only the exceptions that mean the signature is invalid. If the verifier cannot run because a dependency is unavailable, let the exception reach Dex.

| Verifier result | Default response |
| --- | --- |
| `true` | Continue processing |
| `false` | 401 `:rejected` with an empty body |
| Any other value, including `nil` | 500 `:failed` |
| Unexpected exception | 500 `:failed` |
| Parsing fails while reading `payload` | 422 `:malformed` |

A provider may retry a 500. Check its redelivery policy before relying on retries.

### The request contract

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

#### The external URL

Dex uses the forwarded scheme and host, falls back to the request host and includes any mount prefix. If the URL seen by Rails differs from the one the provider signed, supply the public URL explicitly. See the [Twilio example](https://dex.razorjack.net/webhook/recipes/twilio).

```ruby
class TwilioWebhook < Dex::Webhook
  external_url { "https://app.example.com/webhooks/twilio" }
end
```

### Body size

Dex reads at most one byte beyond `webhook_max_body_size` (1 MiB by default). It can reject a large `Content-Length` early and also checks the actual bytes read. Oversized requests get 413 before verification.

```ruby
Dex.configure do |config|
  config.webhook_max_body_size = 5 * 1_048_576   # 5 MiB
end
```

### Parsing

Dex parses the body on first access to `payload` or after verification. Pick one parser per endpoint.

```ruby
parses :json    # the default; the document root must be a JSON object
parses :form    # Rack nested-param semantics (Twilio, Slack slash commands)
parses { |raw_body| JSON.parse(raw_body).last }   # custom
```

The default JSON parser requires an object at the root. Invalid input or encoding produces 422. A custom parser must return a Hash. A different return type means the parser failed and produces 500.

`parses :form` uses Rack's nested parameter rules. The values start as strings. [Typed extraction](https://dex.razorjack.net/webhook/props#coercion) converts them to the types you declare.

## Extracting props

Declare each value that `perform` needs with `prop` or `prop?`. The `at:` option tells Dex where to look in the parsed payload. In this example `amount` is an Integer by the time `perform` runs.

```ruby
class Stripe::ChargeSucceeded < StripeWebhook
  on "charge.succeeded"

  prop :charge_id, String, at: "data.object.id"
  prop :amount, Integer, at: "data.object.amount"
  prop? :receipt_email, String, at: "data.object.receipt_email"

  def perform
    order = Order.find_by(stripe_charge_id: charge_id)
    Order::MarkPaid.new(order: order).call!
  end
end
```

### Paths

Omit `at:` for a top-level key with the same name as the prop.

```ruby
prop :delivery_id_hint, String      # payload["delivery_id_hint"]
```

In a dotted path, numeric segments select array elements.

```ruby
prop :charge_id, String, at: "data.object.id"
prop :first_line, String, at: "data.lines.0.id"   # arrays by index
```

Use an array path for keys that contain dots or look like numbers. Strings and Symbols select hash keys. Integers select array positions. A segment that doesn't match its container counts as a missing path.

```ruby
prop :line_id, String, at: ["data", "lines", 0, "id"]
prop :rate, Float, at: ["tiers", 0, "usage.metered"]   # a key with a dot
prop :first, String, at: ["positions", "0", "sku"]     # a "0" hash key
```

To read every item, extract the array and iterate over it in `perform`. Paths don't support wildcards.

```ruby
prop :lines, _Array(Hash), at: "data.lines"
```

A Hash prop can also hold a whole object.

```ruby
prop :charge, Hash, at: "data.object"
```

### Coercion

Dex uses the same string conversions as [`call_serialized`](https://dex.razorjack.net/operation/calling-convention#call_serialized). For example, `"4999"` becomes an Integer and an ISO 8601 timestamp can become a Time. A callable `coerce:` replaces the string conversion for that prop.

```ruby
prop :created, Time, at: "created", coerce: ->(v) { Time.at(v) }
```

An absent or null optional field becomes `nil`. Missing required fields, conversion failures and type mismatches produce `:malformed` (422). `Dex::InvalidInput` identifies the prop, path and expected type and omits the submitted value.

```text
Stripe::ChargeSucceeded prop :amount at data.object.amount:
expected Integer, path missing or value did not match.
```

### Provider IDs

Declare external identifiers as strings or numbers. Dex rejects `_Ref` in webhook declarations because it would perform a model lookup while reading provider data. Resolve the ID in application code where you can choose the right account and [authorization policy](https://dex.razorjack.net/operation/authorization).

### Inheritance

Subclasses inherit paths and conversions. Redeclare a prop if a new event version moves a field. Each handler must declare its own `on`.

```ruby
class Stripe::ChargeSucceededV2 < Stripe::ChargeSucceeded
  on "charge.succeeded.v2"

  prop :charge_id, String, at: "object.id"   # moved in the new shape
end
```

### Reserved names

`payload`, `metadata`, `call`, `call!`, `perform`, `meta`, `initialize`, `props_to_h`, `after_commit`, `principal` and `actor` are reserved.

### Payload and metadata

Use `payload` for the full parsed document and `metadata` for information about the delivery.

```ruby
def perform
  payload                  # the full parsed document, deep-frozen
  metadata.delivery_id     # provider delivery id (nil when dedup false)
  metadata.execution_id    # wh_...
  metadata.received_at     # Time (UTC)
  metadata.headers         # only persist_headers-allowlisted values
end
```

Request headers can contain credentials. To make a particular header available in `metadata.headers`, list it on the provider class. Inline handlers and background jobs receive the same selection.

```ruby
persist_headers "X-GitHub-Delivery"
```

[Contract exports](https://dex.razorjack.net/webhook/contracts) include declared prop paths and descriptions.

## Dispositions

A duplicate refund and a temporary payment outage both prevent a refund from running. Only the outage is likely to clear on a later attempt. Declare a `discard` code for the first case and a `failure` code for the second.

```ruby
class Stripe::ChargeRefunded < StripeWebhook
  on "charge.refunded"

  prop :charge_id, String, at: "data.object.id"

  discard :already_refunded, "Order was already refunded"   # terminal
  failure :payments_degraded                                # retryable

  def perform
    order = Order.find_by(stripe_charge_id: charge_id)
    discard!(:already_refunded) if order.refunded?
    fail!(:payments_degraded) if PaymentApi.down?
    Order::Refund.new(order: order).call!
  end
end
```

### discard! and fail!

| Call in `perform` | What Dex records | Default inline response |
| --- | --- | --- |
| Return normally | `:handled` | 200 |
| `discard!(:already_refunded)` | `:discarded`, with the reason | 200 |
| `fail!(:payments_degraded)` | `:failed`, eligible for retry | 500 |

Both methods stop execution. An undeclared code raises `ArgumentError`. You can supply a default message for a single `failure` code or pass one as the second argument to `fail!`.

For inline delivery, the provider decides whether to retry. For [async delivery](https://dex.razorjack.net/webhook/async), the response has already gone out and the worker uses your `retries` setting.

### Calling an operation

Use `call!` if a business error should fail the delivery. Dex treats an escaping `Dex::Error` as an unexpected failure, even when the code matches a declared webhook failure. To decide which errors to discard, use `call` and handle the result explicitly.

Returning a `Dex::Err` directly from `perform` is an error. Otherwise the receiver could acknowledge a failed operation as handled.

```ruby
def perform = Order::MarkPaid.new(order: order).call   # rejected
# => ArgumentError: Stripe::ChargeSucceeded#perform returned a Dex::Err
#    (code :card_declined) - an ignored failed result would be acked as
#    handled and the delivery lost. Use call! so failures propagate, or
#    handle the result explicitly (fail!/discard!).
```

### Mapping exceptions

[`rescue_from`](https://dex.razorjack.net/operation/errors#rescue_from) converts a matching exception to a declared webhook failure. The receipt contains the code and no captured exception. You can also use that code with `fail!`.

```ruby
class StripeWebhook < Dex::Webhook
  rescue_from Net::OpenTimeout, Net::ReadTimeout, as: :upstream_timeout
end
```

If an operation raises `Dex::NotAuthorized`, Dex records `:unauthorized`, discards the claim and responds with 200 by default. Changing the response with [`respond`](https://dex.razorjack.net/webhook/receiving) leaves that decision in place. With deduplication enabled, redeliveries count as duplicates.

### Replying to a handshake

Slack expects its challenge back in the response. Use an inline handler for this request.

```ruby
class Slack::UrlVerification < SlackWebhook
  on "url_verification"

  prop :challenge, String

  def perform
    reply!(json: { challenge: challenge })   # body set, implies handled/200
  end
end
```

Pass exactly one of `json:` or `body:` to `reply!`. Only `body:` accepts `content_type:`. The JSON form sets `application/json`. Calling `reply!` in async mode raises.

### Transactions and callbacks

The receiver verifies, routes and extracts the request before the handler's layers run. Custom layers added with `use` wrap handler execution. Dex finishes the claim after the handler pipeline returns.

Transactions are off by default. With `transaction true`, `discard!` and `fail!` roll back the handler's writes and skip `after` callbacks. Normal completion and `reply!` commit. The same [callback forms](https://dex.razorjack.net/operation/callbacks) are available as on operations.

### after_commit

`after_commit` waits for a successful commit, including an enclosing Active Record transaction on Rails 7.2+. Without a transaction, it runs after successful execution.

```ruby
def perform
  order = Order.find_by(stripe_charge_id: charge_id)
  Order::MarkPaid.new(order: order).call!
  after_commit { Order::Paid.publish(order_id: order.id) }
end
```

#### Execution order

Dex reads and verifies the request, parses the payload, routes it and extracts props before running the handler. With deduplication enabled, Dex claims the delivery before execution. An async delivery also needs a stored snapshot and a confirmed enqueue.

Custom layers wrap only the handler. The default order is `disposition → transaction → rescue → callback → perform`. Dex updates the claim after the handler pipeline finishes. Response rendering and instrumentation run outside that pipeline.

## Deduplication

If a sender misses your response, the same request may arrive again. Give Dex a stable identifier that stays the same across attempts.

### Choosing a delivery key

Declare `dedup` on the endpoint. Use the provider's delivery ID, or `dedup false` to process each request independently.

```ruby
class StripeWebhook < Dex::Webhook
  dedup { payload["id"] }   # the provider's delivery id (Stripe's evt_...)
end

class Acme::UsageReported < Dex::Webhook
  dedup false
end
```

A blank or missing key produces `:malformed` (422). Dex combines the key with `source` and hashes the pair with SHA-256. The store keeps the original provider ID in `external_id` for lookups.

### The WebhookDelivery store

Both `dedup { ... }` and `mode :async` require a store. The [generator](https://dex.razorjack.net/webhook/#quick-start) creates an Active Record or Mongoid model and configures it for you.

```ruby
Dex.configure do |config|
  config.webhook_store = WebhookDelivery
end
```

### Concurrent requests

Dex tries to claim the delivery in one database operation. The claim reserves the work for a limited time, called a lease. The default lease is 300 seconds. A shared scheduler renews it during long jobs.

| Existing claim | What happens |
| --- | --- |
| Completed or discarded | Return 200 `:duplicate` and skip `perform`. |
| Still active | Return 503 `:concurrent` with `Retry-After`. |
| Expired | Take over the work and issue a new `whc_` token. |

The store checks the token before recording a result. If the original worker resumes after a takeover, its update is ignored and Dex emits `:webhook_fenced`. A provider redelivery that takes over refreshes the snapshot and retry budget. Internal recovery keeps the attempt count.

### Crash windows and recovery

Schedule `recover` to pick up expired leases and due retries. It enqueues background work again, reruns inline work and marks exhausted failures `abandoned`. Use `prune` to remove old records.

```ruby
Dex::Webhook.recover   # => { reenqueued:, rerun:, abandoned:, skipped: }
Dex::Webhook.prune     # => { completed:, abandoned: }
```

Both methods are available as Rake tasks.

```bash
rake dex:webhooks:recover
rake dex:webhooks:prune
```

### Retention

By default, Dex keeps completed and discarded rows for 30 days and abandoned rows for 90 days. Once a row is gone, the same key can run again. Choose a retention period that covers the sender's retry window.

```ruby
Dex.configure do |config|
  config.webhook_store = WebhookDelivery            # default: nil
  config.webhook_lease = 300                        # seconds
  config.webhook_completed_retention = 30 * 86_400  # seconds
  config.webhook_abandoned_retention = 90 * 86_400  # seconds
end
```

### Repeated effects

A worker may commit an order update and exit before it records completion. A later attempt can call `perform` again. Make the underlying operation safe to repeat, for example by checking a unique payment ID.

```ruby
def perform
  order = Order.find_by(stripe_charge_id: charge_id)
  Order::MarkPaid.new(order: order).call!   # itself idempotent
end
```

See the [idempotency recipe](https://dex.razorjack.net/operation/recipes/idempotency).

## Background delivery

Use `mode :async` for work that can finish after the provider receives a response. Configure a [delivery store](https://dex.razorjack.net/webhook/dedup#the-webhookdelivery-store) and Active Job. If the sender needs a response calculated in `perform`, use an [inline handler](https://dex.razorjack.net/webhook/dispositions) instead.

```ruby
class Stripe::ChargeSucceeded < StripeWebhook
  on "charge.succeeded"
  mode :async, queue: "webhooks"
  retries 3

  prop :charge_id, String, at: "data.object.id"

  def perform
    order = Order.find_by(stripe_charge_id: charge_id)
    Order::MarkPaid.new(order: order).call!
  end
end
```

### Queue and retries

Set the queue on the handler, its provider class or `Dex.configuration.webhook_queue`. The closest declaration wins. Only async handlers accept `retries`.

- `retries 3` schedules three retries after 1, 2 and 4 seconds.
- `retries 3, wait: 10` waits ten seconds each time.
- `retries 3, wait: ->(attempt) { attempt * 5 }` waits 5, 10 and 15 seconds.

### When the provider receives 202

The receiver verifies the request, parses the payload, selects the handler and validates its fields. [Invalid requests and duplicates](https://dex.razorjack.net/webhook/receiving) have their own responses.

For a new delivery, Dex saves the claim and a snapshot in one write. It returns 202 only after enqueue succeeds. If enqueue fails, the provider gets 500 and the saved claim remains available for [recovery](https://dex.razorjack.net/webhook/dedup#crash-windows-and-recovery). Schedule recovery even if the provider retries. It also covers jobs lost after acknowledgement.

### What the worker reads

The job contains a delivery key and claim token. If another worker has taken over, the stale job stops. The snapshot contains the parsed payload, route, delivery metadata, selected headers, actor identifiers and trace.

The worker extracts the props again using the current class. A deployment that changes required fields can therefore affect queued deliveries. Keep older payloads in your [tests](https://dex.razorjack.net/webhook/testing) when changing a contract.

### Identity restoration

By default, the worker constructs `{ type: "webhook", id: source.to_s }` from the class configuration. A custom `actor` requires `Dex.configuration.principal_loader`. The loader must return a principal whose type and ID match the saved values.

```ruby
class ShopifyWebhook < Dex::Webhook
  actor { Shop.find_by!(domain: headers["X-Shopify-Shop-Domain"]) }
end

Dex.configure do |config|
  config.principal_loader = ->(descriptor) do
    Shop.find_by(id: descriptor[:id]) if descriptor[:type] == "shop"
  end
end
```

A missing loader for a custom actor is a configuration error. If the worker cannot find the principal or the identifiers differ, Dex discards the delivery as unauthorized. A loader exception can be retried.

### Tracking retries

Dex records the attempt count and `next_retry_at` and extends the lease through the wait. Redelivery during that interval gets `:concurrent`. Each scheduled retry is a new job, so subscribe to `:webhook_retrying` to see intermediate failures.

```ruby
Dex::Instrumentation.subscribe(:webhook_retrying) do |_name, payload|
  # payload: class:, delivery_key:, attempt_number:, delay:, code:, error:
end
```

After the last attempt Dex marks the claim failed and propagates an unhandled exception to the job backend. If the backend retries the original job, its old token no longer permits another run. Recovery can mark exhausted failures as abandoned.

[Webhook notifications](https://dex.razorjack.net/tooling/instrumentation#webhook-events) include the attempt number on worker completion. A declared failure may have no exception.

### Configuration

```ruby
Dex.configure do |config|
  config.webhook_store = WebhookDelivery   # required for mode :async
  config.webhook_queue = "webhooks"
  config.webhook_max_body_size = 1_048_576
  config.webhook_lease = 300
  config.webhook_completed_retention = 30 * 86_400
  config.webhook_abandoned_retention = 90 * 86_400
  config.principal_loader = ->(descriptor) do
    Shop.find_by(id: descriptor[:id])
  end
end
```

## Receiving requests

### receive and receive! in a controller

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

### Dex::Webhook::Receipt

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

### Default HTTP responses

The provider decides [whether to retry](https://dex.razorjack.net/webhook/recipes/). Override the defaults with `respond`.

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

### Custom responses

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

### Instrumentation

Subscribe to these events through [`Dex::Instrumentation`](https://dex.razorjack.net/tooling/instrumentation).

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

### Tracing

Verified requests add a webhook frame with the `wh_` execution ID. Operations called by the handler share the trace. The default actor uses `type: "webhook"` and the provider source as its ID.

## Contracts

Use `Dex::Webhook.export` to see which provider events your application handles and which fields it reads from each payload.

### Registry

`Dex::Webhook.registry` includes concrete handlers and excludes dispatchers and abstract classes.

```ruby
Dex::Webhook.registry
# => #<Set: {Stripe::ChargeSucceeded, Stripe::ChargeRefunded, ...}>
```

See [Registry and export](https://dex.razorjack.net/tooling/registry) for deregistration and Rails reloading.

### contract and to_h

```ruby
Stripe::ChargeSucceeded.to_h   # == .contract.to_h
# => {
#   name: "Stripe::ChargeSucceeded",
#   description: "Stripe confirmed a charge was collected",
#   source: :stripe,
#   on: ["charge.succeeded"],
#   props: {
#     charge_id: {
#       type: "String", required: true, at: "data.object.id"
#     },
#     amount: {
#       type: "Integer", required: true, at: "data.object.amount"
#     },
#     receipt_email: {
#       type: "Nilable(String)", required: false,
#       at: "data.object.receipt_email"
#     }
#   },
#   discard: [:unknown_order],
#   dedup: true,
#   mode: :inline
# }
```

`dedup` is true when the class declares a block. `failure` lists codes for `fail!`, including those declared by `rescue_from ... as:`. The contract includes the effective `mode`, `queue` and `retries` settings.

### JSON Schema

`contract.to_json_schema(section: :props)` describes the values available to `perform` after extraction and conversion. Each property includes its source path in `x-dex-at`.

```ruby
Stripe::ChargeSucceeded.contract.to_json_schema(section: :props)
# => {
#   "$schema": "https://json-schema.org/draft/2020-12/schema",
#   type: "object",
#   title: "Stripe::ChargeSucceeded",
#   properties: {
#     "charge_id" => {
#       type: "string", "x-dex-at": "data.object.id"
#     },
#     "amount" => {
#       type: "integer", "x-dex-at": "data.object.amount"
#     },
#     "receipt_email" => {
#       oneOf: [{ type: "string" }, { type: "null" }],
#       "x-dex-at": "data.object.receipt_email"
#     }
#   },
#   required: ["charge_id", "amount"],
#   additionalProperties: false
# }
```

The schema covers only the [fields you declare](https://dex.razorjack.net/webhook/props). Use the provider's documentation for the complete request format.

### Bulk export

```ruby
Dex::Webhook.export                         # all concrete classes as hashes
Dex::Webhook.export(format: :json_schema)   # all as JSON Schema
```

Results are sorted by class name.

### Rake tasks

```bash
rake dex:export SECTION=webhooks
rake dex:export SECTION=webhooks FORMAT=json_schema FILE=tmp/webhooks.json
```

The Rake task eager loads the application before reading the registry.

## Testing

Load the helpers explicitly in your test suite.

```ruby
# test/test_helper.rb
require "dex/webhook/test_helpers"

class Minitest::Test
  include Dex::Webhook::TestHelpers
end
```

### Testing a handler

Create an order with `stripe_charge_id: "ch_9"` for the first test. If the provider deduplicates deliveries, configure the [test store](#store-backed-tests) first.

```ruby
class ChargeSucceededTest < Minitest::Test
  include Dex::Webhook::TestHelpers

  testing Stripe::ChargeSucceeded

  def test_marks_order_paid
    receipt = deliver_verified(payload: {
      "id" => "evt_1", "type" => "charge.succeeded",
      "data" => { "object" => { "id" => "ch_9", "amount" => 4999 } }
    })

    assert_handled receipt
    assert Order.find_by!(stripe_charge_id: "ch_9").paid?
  end

  def test_unknown_charge_is_discarded
    receipt = deliver_verified(payload: {
      "id" => "evt_2", "type" => "charge.succeeded",
      "data" => { "object" => { "id" => "ch_missing", "amount" => 4999 } }
    })

    assert_discarded receipt, :unknown_order
  end
end
```

`testing` sets the default class. Override it with `to:` for one request. When you specify `Stripe::ChargeSucceeded`, the request still enters through `StripeWebhook` and has to match the route.

### The two delivery helpers

`deliver_verified` skips signature verification. Dex still parses the request, checks the route and delivery key, extracts props and runs the handler.

Use `deliver_webhook` to test verification too. The [Stripe recipe](https://dex.razorjack.net/webhook/recipes/stripe) includes a signed request and tests for a changed body and an expired timestamp.

Pass either a request from `fixture_request` or keyword arguments.

| Kwarg | Content |
|---|---|
| `payload:` | a Hash, JSON-encoded for you |
| `body:` | raw body bytes (not combinable with `payload:`) |
| `headers:` | header Hash |
| `method:` | HTTP method (default `"POST"`) |
| `url:` | the request URL |
| `content_type:` | Content-Type (default `"application/json"`) |
| `to:` | webhook class, overriding `testing` |

### Raw fixtures

`fixture_request("stripe/charge_succeeded.raw")` reads the bytes in `test/fixtures/webhooks/stripe/charge_succeeded.raw`. Sign synthetic data with a test key. Reformatting JSON or adding a newline changes the signature. For a timestamped signature, freeze time at the fixture timestamp.

Start with an optional request line, then add headers, a blank line and the exact body bytes.

```text
POST /webhooks/stripe HTTP/1.1
Host: app.example.com
Stripe-Signature: t=1492774577,v1=5257a869e7ecebeda32affa62cdca3fa51cad7e77a0e56ff536d0ce8e108d8bd

{"id":"evt_1","type":"charge.succeeded","data":{"object":{"id":"ch_9","amount":4999}}}
```

You can also supply the body alone. Override `webhook_fixture_path` to use another directory.

```ruby
def webhook_fixture_path
  File.join(Dir.pwd, "spec", "fixtures", "webhooks")
end
```

### Assertions

```ruby
assert_handled receipt
assert_accepted receipt          # async: 202 after claim + snapshot + enqueue
assert_discarded receipt, :code  # code optional
assert_unmatched receipt
assert_duplicate receipt
assert_rejected receipt
assert_malformed receipt
assert_failed receipt, :code     # optional failure code
assert_unauthorized receipt
assert_oversized receipt
assert_concurrent receipt
```

Each status has an assertion. On failure, the message includes the actual status and code. For `:failed` it also includes the captured exception.

```text
Expected receipt status :handled, got :failed
Captured exception: NoMethodError: undefined method `paid!' for nil
```

### Store-backed tests

An inline webhook with `dedup false` needs no store. For a `dedup` block or `mode :async`, set `webhook_store` to a fresh in-memory store in each test.

```ruby
def setup
  @store = Dex::Webhook::Store::Memory.new
  Dex.configuration.webhook_store = @store
end

def teardown
  @store.clear!
  Dex.configuration.webhook_store = nil
end

def test_replay_is_a_duplicate
  payload = {
    "id" => "evt_9", "type" => "charge.succeeded",
    "data" => { "object" => { "id" => "ch_9", "amount" => 4999 } }
  }

  assert_handled deliver_verified(payload: payload)
  assert_duplicate deliver_verified(payload: payload)
end
```

`Dex::Webhook::Store::Memory` is thread-safe. It loses all entries on restart and cannot share claims between processes. Use the generated Active Record or Mongoid model in production and in tests that check persisted deliveries.
