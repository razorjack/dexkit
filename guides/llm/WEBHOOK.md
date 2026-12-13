# Dex::Webhook – LLM Reference

Compact reference for AI coding agents. Full docs: https://dex.razorjack.net/webhook/ · Source: https://github.com/razorjack/dexkit

This guide ships inside the gem and matches the installed dexkit version. `bin/rails dex:guides` lists every guide with its path and size.

---

## Reference Webhook

All examples below build on these classes unless noted otherwise:

```ruby
# app/webhooks/stripe_webhook.rb – the provider base owns the envelope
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

# app/webhooks/stripe/charge_succeeded.rb – one class per provider event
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

```ruby
# config/routes.rb – one line per provider; the base class owns its endpoint
post "webhooks/stripe", to: StripeWebhook.endpoint
```

---

## What Dex::Webhook Is

The inbound machine boundary. dexkit has a pattern for human input crossing the boundary (`Dex::Form`); `Dex::Webhook` is its machine sibling: an untrusted foreign document in someone else's schema that must be verified, deduplicated, and translated before it becomes anything internal. Events are trusted facts in our vocabulary; webhooks are claims in theirs.

| Boundary | Input from | Pattern |
|---|---|---|
| Human | Browser forms | `Dex::Form` |
| Machine | External systems | `Dex::Webhook` |

Two-level structure: a **provider base class** declares the envelope mechanics (verification, parsing, routing, dedup, actor – identical across all of a provider's events), and **webhook classes** declare individual events (matching, typed extraction, handling). Reading a webhook class top to bottom tells you what it is, which provider event it answers to, what it extracts, which deliveries it deliberately drops, and what it does.

### Class Roles

Roles come from declarations a class owns **locally**, never from inherited state:

- **`route` declared locally** – dispatcher: owns an endpoint, routes deliveries, never handles them itself.
- **`on` declared locally** – concrete webhook class. `on` is **not inherited**: a subclass of a concrete webhook does not silently answer for its parent's events.
- **Both on one class raises** `ArgumentError` – no accidental hybrids. Nested dispatchers (a `route` under another dispatcher) are also rejected at declaration.
- **`abstract`** – a shared base under a dispatcher that neither dispatches nor handles. A class under a dispatcher declaring neither `on` nor `abstract` is an error, reported when routing loads – "I forgot `on`" must not look like "shared base".
- **A class with none of `route`/`on`/`abstract` and a `verify` of its own** is a single-webhook class: it owns an endpoint and matches every delivery on it – the zero-config path for providers with one payload shape:

```ruby
class Acme::UsageReported < Dex::Webhook
  source :acme
  verify { secure_compare(headers["X-Acme-Token"], Rails.application.credentials.acme_token) }
  dedup false

  prop :account_id, String
  prop :units, Integer, at: "usage.units"

  def perform = Billing::RecordUsage.new(account_id:, units:).call!
end
```

`Dex::Webhook.registry` lists concrete webhook classes only – dispatchers and abstract bases are excluded.

---

## Envelope DSL (provider base)

Two groups of declarations, resolved at two different times, and the split is **enforced** (declaring an envelope-owner DSL on a routed leaf raises at load – it could never take effect there):

| Group | Resolved from | DSLs |
|---|---|---|
| Envelope | the endpoint owner, before routing | `source`, `verify`, `parses`, `route`, `dedup`, `unmatched`, `external_url` |
| Event (target) | the matched class | `on`, `prop ... at:`, `discard` / `failure`, `actor`, `mode`, `queue`, `retries`, `respond` |

`actor` is target-level (a routed leaf may override the provider default), even though it reads like envelope machinery.

### source

```ruby
source :stripe   # Symbol, required on every endpoint owner
```

Names the provider. Flows into the default actor (`webhook:stripe`), instrumentation payloads, dedup key namespacing, and export. Declared once on the provider base, inherited by all its webhooks.

### verify – required, strictly boolean

```ruby
verify do
  Stripe::Webhook::Signature.verify_header(raw_body, headers["Stripe-Signature"], secret)
rescue Stripe::SignatureVerificationError
  false
end

verify StripeVerifier   # anything responding to call(request) → boolean
verify false            # explicit opt-out (mTLS, private network, gateway-verified)
```

Runs before anything else, evaluated on the request contract (below). The result contract is **strictly `true` or `false`**:

- **`false`** – "I checked the signature and it is wrong": 401 `:rejected`, nothing else runs, no detail leaked to the caller.
- **`true`** – proceed.
- **Anything else – including `nil` – is a verifier bug**: 500 `:failed`. A trailing expression accidentally returning `nil` must not quietly tell the provider "unauthorized".
- **A raised exception is a failure, not a rejection**: 500 `:failed`. A secrets-manager outage or SDK change must not masquerade as "invalid signature" – the safe default lets the provider redeliver. Rescue known signature exceptions into `false` yourself, as the reference example shows.
- If the verify block touches `payload` and *parsing* fails, that is `:malformed` (422), not a verifier crash – classified by what broke, not where it was observed.

An endpoint owner with no `verify` stance raises at mount time. `verify false` is the deliberate, greppable opt-out. Declaring `verify` on a class under a dispatcher raises at declaration – verification runs on the dispatcher's endpoint before routing, so a leaf verifier could never run. dexkit ships no built-in signature schemes – the block owns the wiring; the provider gem owns the crypto (copy-ready verify blocks for Stripe, GitHub, Shopify, Slack, Twilio live in the docs' recipes).

### parses

```ruby
parses :json                                    # default; document root must be a JSON object
parses :form                                    # Rack nested-param semantics
parses { |raw_body| JSON.parse(raw_body).last } # custom – must return a Hash
```

Unparseable bodies and encoding failures are `:malformed`. A JSON root that is not an object is `:malformed`, prompting a wrapping parser; a *custom* parser returning a non-Hash is a failure (500) – prop extraction addresses into a document root. Form values reach props through the same strict serialized-boundary coercion the rest of the library uses (`"4999"` becomes `Integer` by the one shared mechanism).

### route and on – one envelope, many events

```ruby
# provider base: how to read the discriminator
route { payload["type"] }             # Stripe: in the payload
route { headers["X-GitHub-Event"] }   # GitHub: in a header

# webhook class: which discriminator values are mine
on "charge.succeeded"
on "charge.captured", "charge.succeeded"   # multiple values, same handling
```

`on` values must be non-blank Strings. Duplicate `on` values under one dispatcher raise when routing loads, naming both classes. A `route` block returning nil, blank, or a non-String means the envelope contract is broken – `:malformed`, never "unmatched". A route value matching no class is **acked and ignored** – 200, status `:unmatched` (providers add event types constantly; you subscribe to more than you handle). Opt into strictness on the base:

```ruby
unmatched :error   # unknown events answer 422 (default: :ignore → 200)
```

### dedup – required stance

```ruby
dedup { payload["id"] }   # the provider's delivery id (Stripe's evt_...)
dedup false               # explicit: no delivery dedup
```

The stance is required on every endpoint owner, like `verify` – the most important delivery guarantee must not be silently absent. `dedup { ... }` requires a configured `webhook_store` (raises at mount, pointing at the generator). A nil or blank dedup key is `:malformed` – never a shared `""` key collapsing all deliveries into one. Protocol details under Dedup & the Delivery Store.

### actor

```ruby
# default (no declaration): { type: "webhook", id: source.to_s } – e.g. webhook:stripe
actor { { type: :tenant, id: payload["account"] } }   # bind delivery to a principal
```

The block runs only after verification, evaluated on the request contract. The actor is installed via `Dex.with_actor` around `perform`, so downstream authorized operations see it. Custom actors must be restorable principals: on `mode :async` webhooks, the reduced `{type, id}` is restored through `Dex.configuration.principal_loader` on the worker – a custom `actor` block on an async webhook with no `principal_loader` configured raises at declaration/boot, not at 3am on the worker. The default actor needs no loader – the worker reconstructs it from class config.

### persist_headers

```ruby
persist_headers "Stripe-Signature", "X-GitHub-Delivery"
```

Raw headers are never part of `perform`'s surface in either mode – headers are a boundary concern (verify, route, dedup, actor), and header sets carry secrets that must never ride a queue. A header a handler genuinely needs is allowlisted into `metadata.headers` explicitly. Uniform across modes: inline and async see the same allowlisted set.

### respond – provider-tunable rendering

```ruby
respond do |receipt, response|
  response.header "X-Slack-No-Retry", "1" if receipt.status == :discarded
end
```

Runs in fixed finalization with the frozen receipt and a constrained response surface – setters only, never the raw response object:

- `response.status(code)` – Integer HTTP status (reads with no argument)
- `response.header(name, value)` – String name and value
- `response.body(str)` – String body (reads with no argument)
- `response.json(hash)` – sets the body to JSON and the Content-Type header

Default response bodies are empty – internal codes are for logs and receipts, not for whoever is POSTing. A raising `respond` block turns the wire answer into a 500 with the exception captured; the delivery outcome (and its claim) stands.

### external_url

```ruby
external_url { "https://app.example.com/webhooks/twilio" }
```

Replaces the proxy-aware computation behind `url` (see below) for deployments where `X-Forwarded-*` headers are wrong or absent – Twilio signs the exact external URL, so this must be correct. The block is evaluated on the request contract, so `headers` etc. are available.

---

## The Request Contract

`verify`, `route`, `dedup`, `actor`, and `external_url` blocks are instance-evaluated on a small, precise request abstraction – not the Rack env. Their available surface is exactly:

| Method | Content |
|---|---|
| `raw_body` | Exact body bytes (frozen, binary encoding) – what signatures are computed over |
| `headers` | Case-insensitive access: `headers["Stripe-Signature"]`, `headers.key?(name)`, `headers.to_h` |
| `url` | The *externally visible* URL, resolved proxy-aware (`X-Forwarded-Proto`/`-Host`, mount prefix included) – what Twilio signs |
| `method` | HTTP method, uppercase String |
| `content_type` | The Content-Type header value |
| `query` | Query params as a String-keyed Hash, stdlib-parsed (no Rack) – for query-challenge verification |
| `payload` | Lazily parsed body (per `parses`), deep-frozen Hash |
| `secure_compare(a, b)` | Constant-time String comparison for token-style verification |

Body reads are bounded by `Dex.configuration.webhook_max_body_size` (default 1 MiB); over the limit is 413 `:oversized` before verification or parsing touch memory (`Content-Length` is never trusted).

---

## Typed Extraction: prop ... at:

```ruby
prop :charge_id, String, at: "data.object.id"
prop :amount, Integer, at: "data.object.amount"
prop? :receipt_email, String, at: "data.object.receipt_email"
prop :charge, Hash, at: "data.object"                     # grab a subtree
prop :created, Time, at: "created", coerce: ->(v) { Time.at(v) }
prop :line_id, String, at: ["data", "lines", 0, "id"]     # array form
prop :delivery_id_hint, String                            # no at: – top-level key of same name
```

`prop` is the library's one word for typed input; here it gains `at:` – a path into the parsed payload. Every declaration is simultaneously extraction, type validation (Literal), and documentation of exactly which slice of the provider's document the app depends on. Same Literal type cheatsheet as Operation (`_Array(String)`, `_Union(...)`, `_Nilable(...)`, ...). `desc:` is supported and flows into export.

- `at:` defaults to the prop name at the top level.
- **String form**: dot-separated; integer-looking segments index arrays (`"data.lines.0.id"`). Addressing is strict: String segments only enter Hashes, Integer segments only index Arrays.
- **Array form**: the precise escape hatch – String/Symbol segments are hash keys, Integer segments are array indexes, so keys containing dots and *numeric hash keys* are expressible unambiguously. No wildcards, no JSONPath – iterate in `perform` over an extracted array prop.
- **String values parse through the shared scalar boundary table**: `"4999"` → `Integer`, `"0.5"` → `Float`, ISO 8601 strings → `Time` – form bodies and string-typed JSON coerce by the one shared mechanism.
- **`coerce:`** (anything responding to `call`) replaces the built-in string parsing for that prop. Strict boundary semantics: a coercion failure is `:malformed`, never silently nil.
- **Missing required path or type mismatch = `:malformed`** (422 – redelivery cannot fix a schema mismatch), raised as `Dex::InvalidInput` carrying the class, prop, path, and expected type – **never the offending value**. Value-blind: safe to log, relay, and page on without leaking PII from foreign payloads.
- **`prop?` paths that are absent or null resolve to nil.**
- **`_Ref` is rejected at declaration** with a prescriptive message. Webhook payloads carry *the provider's* identifiers; auto-fetching records from untrusted input would let a forged payload choose a database read. Declare external IDs as `String`/`Integer` and resolve them inside an authorized operation (`Order.find_by(stripe_charge_id:)`).

Paths and coercions are inherited and overridable per prop – a subclass can redeclare a prop with a different `at:`.

Reserved names: `payload`, `metadata`, `call`, `call!`, `perform`, `meta`, `initialize`, `props_to_h`, `after_commit`, `principal`, `actor`.

---

## perform

`perform` is user territory. Props are typed reader methods; `payload` (the parsed, deep-frozen document) and `metadata` are the escape hatch. The canonical `perform` delegates to an operation or publishes an event – longer than ~5 lines is a smell.

```ruby
def perform
  metadata.delivery_id     # provider delivery id (nil when dedup false)
  metadata.execution_id    # wh_...
  metadata.received_at     # Time (UTC)
  metadata.headers         # only persist_headers-allowlisted values
  payload                  # full parsed document, frozen

  order = Order.find_by(stripe_charge_id: charge_id)
  discard!(:unknown_order) unless order
  Order::MarkPaid.new(order: order).call!
end
```

The `perform` surface is identical in `:inline` and `:async` mode – mode must not change the API a class is written against.

### Declaring each delivery's fate

Retryability is orthogonal to the business/infrastructure distinction, so it gets its own verb pair – declared, typo-checked, never inferred:

```ruby
discard :already_refunded, "Order was already refunded"   # terminal
failure :payments_degraded                                # retryable

def perform
  discard!(:already_refunded) if order.refunded?   # done forever → 200
  fail!(:payments_degraded) if PaymentApi.down?    # try later    → 500
  Order::Refund.new(order: order).call!
end
```

- **`discard!(code)`** – terminal: we understood the delivery and never want it redelivered. Records the code on the receipt and the claim, answers 200.
- **`fail!(code, message = nil)`** – declared retryable failure: answered 500 so the provider's redelivery machinery (or the webhook's own `retries`) can save us. The claim records the attempt.
- A trailing String on `discard`/`failure` declares a default message for that one code (a message takes exactly one code). Calling `discard!`/`fail!` with an undeclared code raises `ArgumentError` naming the declared codes.
- Codes mapped via `rescue_from ... as:` count as declared `fail!` dispositions (see Pipeline).

### Boundary rules inside perform

- **An escaped `Dex::Error` from nested `call!` is ALWAYS an unexpected failure** (500, claim `failed`) – never a webhook disposition. Dispositions travel on their own tagged channel, so `fail!(:payments_degraded)` from the webhook and a `Dex::Error(:payments_degraded)` escaping a nested operation can never be confused.
- **A returned `Dex::Err` is rejected prescriptively.** `def perform = Order::MarkPaid.call(...)` would ack a failed payment as handled – a money-losing footgun. The receiver fails the delivery with a message telling you to use `call!` or handle the result explicitly.
- **`Dex::NotAuthorized` from downstream authorized operations is terminal**: recorded as `:unauthorized` on the receipt (code `"unauthorized"` on the claim), acknowledged 200 – denial is a decision, and redelivery does not change policy. Render 403 via `respond` if you want it visible on provider dashboards; the claim stays terminal either way, so retries land as duplicates.

### reply! – inline handshakes

```ruby
class Stripe::AccountPing < StripeWebhook
  on "account.ping"
  prop :challenge, String

  def perform
    reply!(json: { challenge: challenge })   # sets body, implies handled/200
  end
end
```

`reply!(json:)` or `reply!(body:, content_type:)` – exactly one of `json:`/`body:`; `content_type:` only applies to `body:` (`json:` is always `application/json`). **Inline-only**: in `mode :async` the response went out at 202, so `reply!` raises prescriptively – handshake webhooks are `mode :inline`.

### after_commit

Available as in Operation/Handler: blocks defer until the webhook-level transaction commits (`transaction true`) – or, with the default `transaction false`, until any ambient transaction commits, else they run right after a successful `perform`.

---

## Execution: mode, queue, retries, pipeline

```ruby
class Stripe::ChargeSucceeded < StripeWebhook
  on "charge.succeeded"
  mode :async, queue: "webhooks"
  retries 3
  # ...
end
```

- `mode :inline` (default) – `perform` runs in the request; the wire answer reflects the outcome.
- `mode :async` – ack 202 fast, work on a worker. Requires a configured `webhook_store` (validated when routing loads). See Async below.
- `queue "name"` – per webhook, per provider base, or globally via `Dex.configuration.webhook_queue`.
- `retries 3` / `retries 3, wait: 10` / `retries 3, wait: ->(attempt) { attempt * 5 }` – async-only (combining with `mode :inline` raises `ArgumentError`). Default backoff is exponential (1s, 2s, 4s, ...).

### The trusted execution pipeline

The boundary phases are fixed and executor-owned – not a pipeline, nothing to remove, reorder, shadow, or wrap:

```text
fixed receiver: read → verify → parse → route → extract → claim/snapshot → enqueue-or-execute
trusted execution: [ disposition → transaction → rescue → callback ] → perform
fixed finalization: complete/discard/fail claim (fenced) → respond → instrument
```

What wraps `perform` is a real dexkit pipeline:

- **`transaction` – default `false`** (Handler's default, not Operation's): the canonical `perform` delegates to operations that own their own transactions. `transaction true` opts in; `discard!`/`fail!` roll the webhook-level transaction back, `reply!` and normal completion commit.
- **`rescue_from ExceptionClass, as: :code, message: "..."`** – same registration and matching rules as Operation, but a matched exception feeds the tagged disposition channel as a declared `fail!` disposition (receipt `:failed` with the code, no captured exception) instead of raising `Dex::Error`.
- **`before` / `after` / `around`** – same callback DSL as Operation/Handler; `after` callbacks are skipped on error dispositions.
- **`use CustomLayer, as: :name`** – adds custom layers here and only here.

Claim completion happens in fixed finalization, after the entire trusted pipeline – a layer never observes a delivery already marked completed, and a crash anywhere in trusted execution reliably lands `failed`.

---

## Receiving

### Mounting

```ruby
# config/routes.rb – the endpoint is a frozen Rack-callable
post "webhooks/stripe", to: StripeWebhook.endpoint
```

For apps that want their controller in the loop:

```ruby
class WebhooksController < ActionController::API
  def stripe
    receipt = StripeWebhook.receive(request)
    receipt.response_headers.each { |name, value| response.set_header(name, value) }
    render plain: receipt.response_body, status: receipt.http_status
  end
end
```

`receive` accepts a Rack env Hash or anything responding to `#env` (`ActionDispatch::Request`, `Rack::Request`). Two forms:

- **`receive(request)`** – never raises: every outcome, including captured exceptions, becomes a `Receipt` (a store outage, receiver bug, or `NotImplementedError` from an unimplemented `#perform` is captured, instrumented, answered 500 – never raised at the provider).
- **`receive!(request)`** – re-raises the captured exception after recording it, for callers whose middleware owns error tracking.

Endpoint requirements are validated at mount (`endpoint`) and on every receive: `verify` stance + `dedup` stance + `source` are required; `dedup { ... }` and `mode :async` require a configured `webhook_store`. Receiving on a routed leaf raises prescriptively – mount the dispatcher. The mounted endpoint is **reload-safe**: it stores the class name and re-resolves the constant on every call, so it follows Zeitwerk reloads instead of pinning a dead class object.

### Dex::Webhook::Receipt

A frozen value object:

| Field | Content |
|---|---|
| `status` | one of the statuses below |
| `code` | the `discard!`/`fail!` code, when one was declared |
| `http_status` | resolved HTTP status for this outcome |
| `webhook_class`, `execution_id`, `delivery_id` | identification (`execution_id` is `wh_...`) |
| `response_headers`, `response_body` | what `respond`/`reply!` decided (defaults: empty body) |
| `exception` | the captured exception, nil unless `:failed` |

Predicates: one per status – `handled?`, `accepted?`, `duplicate?`, `concurrent?`, `unmatched?`, `discarded?`, `rejected?`, `malformed?`, `oversized?`, `unauthorized?`, `failed?`.

### Status → default HTTP rendering

Dex's outcome classification with default rendering – not promises about provider behavior. Rendering is provider-tunable via `respond`:

| Status | Meaning | Default |
|---|---|---:|
| `:handled` | `perform` completed (inline) | 200 |
| `:duplicate` | delivery key already terminal – `perform` never ran | 200 |
| `:unmatched` | route value matches no class (`unmatched :error` renders 422) | 200 |
| `:discarded` | `discard!` – terminal, never redeliver | 200 |
| `:unauthorized` | `Dex::NotAuthorized` downstream – terminal decision | 200 |
| `:accepted` | async: claimed, snapshotted, enqueue confirmed | 202 |
| `:rejected` | verification returned false | 401 |
| `:oversized` | body over `webhook_max_body_size` | 413 |
| `:malformed` | parse/route/dedup/extraction contract broken | 422 |
| `:concurrent` | live lease – another delivery of this key is in flight | 503 + `Retry-After` |
| `:failed` | `fail!`, exception, verifier bug, store outage | 500 |

---

## Dedup & the Delivery Store

Providers deliver at-least-once; duplicates are a *when*. "Check then insert" cannot survive concurrent deliveries or crashes, so dedup is a protocol of **leased, fenced claims** on a single `WebhookDelivery` store (one ActiveRecord or Mongoid model, configured via `Dex.configuration.webhook_store`; the generator creates it):

```text
claim (atomic, unique on key; issues claim_token + lease_until)
  → processing (lease renewed while working / awaiting scheduled retry)
      → completed | discarded | failed (reclaimable) → abandoned
  expired lease → atomic takeover (fresh whc_ token; old token fenced out)
```

- The claim key is a bounded SHA-256 digest of `source` + the dedup value; the raw provider delivery ID is stored alongside for support.
- A key already `completed`/`discarded` is a **duplicate** – 200, `perform` never runs.
- A live lease (`lease_until` in the future, duration `Dex.configuration.webhook_lease`, default 300s) is a **concurrent delivery** – 503 + `Retry-After`.
- An expired lease is taken over atomically with a fresh `whc_...` fencing token. Every terminal transition is compare-and-swap on the caller's token – a stalled worker waking up after takeover cannot overwrite the new owner's outcome; its result is dropped and instrumented (`:webhook_fenced`).
- **What dedup is not**: delivery deduplication is not exactly-once side effects – a fenced-out worker may already have committed them. `perform` delegates to idempotent operations; dedup removes the common case, idempotent operations close the window dedup cannot.

### Recovery & retention

A persisted-but-abandoned delivery (crash between claim and enqueue, job lost after 202, worker death mid-run) is only durable if something re-drives it:

```ruby
Dex::Webhook.recover   # => { reenqueued:, rerun:, abandoned:, skipped: }
Dex::Webhook.prune     # => { completed:, abandoned: }
```

- `recover` is idempotent: scans expired leases and failed-with-due-retry rows, re-enqueues async deliveries, re-runs inline ones, and abandons failures past their retry budget. Scheduling policy is yours – cron it every minute, wire it to your supervisor, or run it after deploys.
- `prune` deletes terminal rows past retention: `completed`/`discarded` after `Dex.configuration.webhook_completed_retention` (default 30 days), `abandoned` after `webhook_abandoned_retention` (default 90 days).
- Rake tasks: `rake dex:webhooks:recover`, `rake dex:webhooks:prune`.

---

## Async

`mode :async` is durability-first. Before answering **202** (`:accepted`), the receiver has: verified, parsed, routed, extracted and validated props, and – **in one atomic store write** – claimed the delivery and persisted its immutable normalized snapshot; then confirmed the enqueue. Any failure in that chain is a 500 – the provider still holds the delivery. The remaining crash windows (snapshot committed but enqueue failed; job lost after 202; worker death mid-run) are exactly what `recover` re-drives – the snapshot row *is* an outbox, and an outbox is only real if something scans it.

On the worker:

- The job carries the delivery key and claim token, never a live request. It renews the lease first – a fenced renewal means a takeover happened and the job drops its work.
- **Props are re-extracted and revalidated from the snapshot payload against the CURRENT class contract** – a deploy may have changed the contract between enqueue and run; stale-shaped work fails loudly instead of running on yesterday's assumptions. The snapshot stores **only** the parsed payload (no serialized props) – the payload is the single source of truth on redrive.
- **Identity restoration follows the identity contract** – queued claims never become authority:
  - Default actor `{ type: "webhook", id: source }` is reconstructed from trusted class configuration – nothing rode the queue, no loader needed.
  - A custom actor's reduced `{type, id}` restores through `Dex.configuration.principal_loader`. Missing loader, nil loader result, or type mismatch is a denial – fails closed, terminal, claim discarded with code `"unauthorized"`. A raising loader is a retryable infrastructure failure.
- `retries` applies with `attempts` and `next_retry_at` recorded on the claim (lease renewed through the retry window, so provider redeliveries answer `:concurrent` instead of double-running). Retries are self-managed re-enqueues – each retry looks like a fresh successful job to the queue backend, so subscribe to `:webhook_retrying` for intermediate failures. Exhaustion marks the claim `failed` and re-raises; `recover`/`prune` later mark it `abandoned`. If the queue backend has its own retry policy, its reruns carry the spent claim token and no-op via `acquire` – harmless ghost entries in its retry/dead sets.
- Long-running work keeps its lease alive through a single process-wide heartbeat scheduler (fork-safe), not a thread per delivery – millisecond-scale requests never renew.
- Every worker run emits `:webhook_finished` (with `attempt:`); a terminal failure also emits `:webhook_failed` (with `exception: nil` for a declared `fail!`).
- The trace continues from the snapshot's dump – the worker execution renders in the same trace as the original receive.

---

## Rails Installation

```bash
bin/rails generate dex:webhook stripe
```

First run creates the `WebhookDelivery` migration + model and the initializer; every run creates `app/webhooks/stripe_webhook.rb` with a TODO verify block, the route line, and a first verifier test with a raw fixture placeholder.

```ruby
# config/initializers/webhooks.rb (generated)
Rails.application.config.to_prepare do
  Dex.configure { |config| config.webhook_store = WebhookDelivery }
  Dex::Webhook.reset_routing!
  Rails.autoloaders.main.eager_load_dir(Rails.root.join("app/webhooks"))
end
```

Why: referencing `StripeWebhook` in routes does not make Zeitwerk load the `Stripe::*` leaf classes – without the eager load, development reports valid deliveries as `:unmatched` after every reload. `reset_routing!` rebuilds routing tables against the freshly loaded class set; routing validation (duplicate `on`, missing `on`/`abstract` under a dispatcher, async custom actor without `principal_loader`) runs against that set.

### Naming conventions

Provider bases: `StripeWebhook` in `app/webhooks/stripe_webhook.rb`. Webhook classes are named for the provider's fact, past tense, namespaced under the provider: `Stripe::ChargeSucceeded` in `app/webhooks/stripe/charge_succeeded.rb`, `Github::PushReceived`, `Twilio::MessageDelivered`. The grammatical rhyme with events (`Order::Placed`) is intentional – both are facts; one is foreign, one is ours.

---

## Tracing & Instrumentation

Verification passing installs the actor, which seeds the actor frame; the webhook pushes a `Frame::External` (`kind: "webhook"`) with the `wh_...` execution ID in structured frame data:

```text
webhook:stripe > Stripe::ChargeSucceeded [webhook] > Order::MarkPaid(op_3kPm8N)
```

Lifecycle notifications via `Dex::Instrumentation.subscribe`:

- **`:webhook_received`** – entry, before verification: `source:`, `class:`, `execution_id:`, `trace_id:`.
- **`:webhook_finished`** – every inline outcome AND every async worker run: `status:`, `code:`, `duration_ms:`, `source:`, `route:`, `class:`, `execution_id:`, `delivery_id:`, `trace_id:`, reduced `actor:` `{type, id}` (worker runs add `attempt:`). **Never body, headers, payload, or props** – value-blind. `trace_id` on early outcomes falls back to the ambient trace so received/finished always correlate.
- **`:webhook_failed`** – any terminal failure, carrying `exception:` plus the finished payload for error-tracker subscribers. `exception:` is **nil** for a declared `fail!` code with no underlying exception – subscribers must handle that.
- **`:webhook_retrying`** – async retry scheduled: `class:`, `delivery_key:`, `attempt_number:`, `delay:`, `code:`, `error:`.
- **`:webhook_fenced`** – a stale owner's transition was dropped: `key:`, `webhook_class:`, `intended_status:`.
- **`:webhook_recovered`** / **`:webhook_pruned`** – once per `Dex::Webhook.recover` (`reenqueued:`, `rerun:`, `abandoned:`, `skipped:`) / `.prune` (`completed:`, `abandoned:`).

---

## Introspection & Export

```ruby
Dex::Webhook.registry   # concrete webhook classes only (no dispatchers, no abstract bases)

Stripe::ChargeSucceeded.to_h   # == .contract.to_h
# => { name: "Stripe::ChargeSucceeded", description: "...", source: :stripe,
#      on: ["charge.succeeded"],
#      props: { charge_id: { type: "String", required: true, at: "$.data.object.id" }, ... },
#      discard: [:unknown_order], dedup: true, mode: :inline }
#    (dedup: true for a block, false for `dedup false`; mode/queue/retries as declared)

Stripe::ChargeSucceeded.contract.to_json_schema(section: :props)
# JSON Schema for the NORMALIZED EXTRACTED PROPS – the shape perform sees – with each
# property carrying an x-dex-at extension recording its payload path. A foreign-document
# schema is deliberately not offered: we don't own the provider's schema.

Dex::Webhook.export                         # all concrete classes as hashes
Dex::Webhook.export(format: :json_schema)   # all as JSON Schema
```

`rake dex:export SECTION=webhooks` – the machine-readable inventory of every external event the app consumes and which field paths it depends on.

---

## Configuration

```ruby
# config/initializers/dexkit.rb
Dex.configure do |config|
  config.webhook_store = WebhookDelivery      # delivery store model (default: nil)
  config.webhook_queue = "webhooks"           # global async queue (default: nil)
  config.webhook_max_body_size = 1_048_576    # bytes; over it → 413 (default: 1 MiB)
  config.webhook_lease = 300                  # claim lease seconds (default: 300)
  config.webhook_completed_retention = 30 * 86_400   # prune completed/discarded (default: 30 days)
  config.webhook_abandoned_retention = 90 * 86_400   # prune abandoned (default: 90 days)
  # required for custom actors on async webhooks
  config.principal_loader = ->(descriptor) { Tenant.find_by(id: descriptor[:id]) }
end
```

Inline webhooks with `dedup false` work with zero configuration; `dedup { ... }` and `mode :async` need `webhook_store` (the generated model in production, or `Dex::Webhook::Store::Memory.new` in tests).

---

## Testing

```ruby
# test/test_helper.rb
require "dex/webhook/test_helpers"

class Minitest::Test
  include Dex::Webhook::TestHelpers
end
```

Not autoloaded – stays out of production.

### Delivering

`testing` declares the subject class once; `to:` overrides per call. Both helpers resolve the endpoint owner from a routed leaf automatically – delivering "to" `Stripe::ChargeSucceeded` enters through `StripeWebhook`'s endpoint.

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
    assert order.reload.paid?
  end

  def test_unknown_charge_is_discarded
    receipt = deliver_verified(payload: stripe_payload(charge: "ch_missing"))
    assert_discarded receipt, :unknown_order
  end

  def test_signature_actually_verifies
    receipt = deliver_webhook(fixture_request("stripe/charge_succeeded.raw"))
    assert_handled receipt
  end
end
```

- **`deliver_verified(...)`** – delivers as-if-already-verified. The bypass is explicit in the *name* and covers ONLY verification: parse, route, extract, dedup, and execution all run for real. The honest everyday unit-test tool – extraction and `perform` tests shouldn't compute real signatures.
- **`deliver_webhook(...)`** – the real flow, verification included, for verifier tests against raw fixtures.

Both take either a request positionally (a `fixture_request` result) or kwargs: `payload:` (a Hash, JSON-encoded for you) or `body:` (raw bytes) – not both – plus `headers:`, `method:`, `url:`, `content_type:`, and `to:`.

### Raw fixtures

`fixture_request("stripe/charge_succeeded.raw")` reads raw bytes from `test/fixtures/webhooks/` – copy a real delivery from the provider dashboard, replay forever. Raw bytes are what make verifier tests possible at all. Format: an optional request line, header lines, a blank line, then the exact body bytes; a file that is only body bytes also works:

```text
POST /webhooks/stripe HTTP/1.1
Host: app.example.com
Stripe-Signature: t=1492774577,v1=5257a86...

{"id":"evt_1","type":"charge.succeeded",...}
```

Override `webhook_fixture_path` in the test class to relocate fixtures.

### Assertions

```ruby
assert_handled receipt
assert_accepted receipt              # async: 202 after claim + snapshot + enqueue
assert_discarded receipt, :code      # code optional
assert_unmatched receipt
assert_duplicate receipt
assert_rejected receipt
assert_malformed receipt
assert_failed receipt, :code         # code optional — the fail! disposition
assert_unauthorized receipt
assert_oversized receipt
assert_concurrent receipt
```

One assertion per receipt status. Failure messages carry the receipt's actual status and, for `:failed`, the captured exception – a surprising outcome explains itself.

Dedup-backed tests (`assert_duplicate`, claim rows, async) need a configured `webhook_store`. In a unit test the fastest one is the in-memory store – **no database required**:

```ruby
def setup
  @store = Dex::Webhook::Store::Memory.new
  Dex.configuration.webhook_store = @store
end

def teardown
  @store.clear!
  Dex.configuration.webhook_store = nil
end
```

`Dex::Webhook::Store::Memory` passes the full store conformance suite. It is test infrastructure, not a production store (in-process, no durability). Integration tests that assert on persisted rows point `webhook_store` at the generated model instead.

---

**End of reference.**
