# Dex Integration Primitives – LLM Reference

Compact reference for AI coding agents. Full docs: https://dex.razorjack.net/tooling/integration · Source: https://github.com/razorjack/dexkit

Reference only. Copy the relevant sections into your application's agent instructions manually. `rake dex:guides` does not install this guide.

These primitives are generic building blocks for integrations – exposure to external callers, identity and authorization, observability, event replay, JSON dispatch, outcome serialization, custom queue consumers. Each is independently useful. None is tied to a specific transport or infrastructure.

---

## Dex::Wire – canonical outcome codec

Encodes and decodes operation outcomes (Ok / Err / uncaught-exception) as JSON-safe hashes.

```ruby
# Execute + encode in one step.
hash = Dex::Wire.execute(operation: "Order::Place", service: "orders") do
  Order::Place.call(customer: 42, product: 7, quantity: 2)
end
# => { status: "ok", value: "ord_123" }
# => { status: "error", code: "out_of_stock", message: "...", details: {...} }
# => { status: "failed", service: "orders", operation: "Order::Place",
#      exception_class: "RuntimeError", exception_message: "...", trace_id: "tr_..." }
# => { status: "denied", operation: "Order::Place", action: "place",
#      actor: { type: "user", id: "7" }, target: { class: "Order", id: "42" },
#      trace_id: "tr_..." }

# Direct encode of a known Ok/Err.
Dex::Wire.encode(result)

# Sentinel for routing layers – "this key is unknown."
Dex::Wire.not_found(key: "orders.unknown")
# => { status: "not_found", key: "orders.unknown" }

# Decode.
Dex::Wire.decode(hash)                             # Dex::Ok | Dex::Err
Dex::Wire.decode(status: "failed", ...)            # raises Dex::Wire::FailedOutcome
Dex::Wire.decode(status: "denied", ...)            # raises reconstructed Dex::NotAuthorized
Dex::Wire.decode(status: "not_found", key: "x")    # raises Dex::Wire::NotFound
Dex::Wire.decode(status: "weird", ...)             # raises Dex::Wire::MalformedResponse
```

`FailedOutcome` carries `service`, `operation`, `exception_class`, `exception_message`, `trace_id`. `NotFound` carries `key`. Both string and symbol keys decode. `service` and `operation` are nil-safe.

`status: "denied"`: `execute` catches `Dex::NotAuthorized` before the generic failure capture – denial is a decision, not a crash. The payload carries only reduced descriptors (`actor` is `{ type, id }`), with absent fields omitted; there is no `Dex::Denied` result class. Contrast: `Dex::Kiosk.call` scrubs denial into `Err(:not_authorized)` at its own boundary, so an encoded kiosk outcome is a normal `{ status: "error", code: "not_authorized" }`.

Use for: audit log outcomes, async job result storage, cross-process replies, replay-from-storage.

---

## Dex::Wire::Strict – strict JSON projection

Where `Wire::Sanitizer` coerces anything into a JSON-safe shape (fine for telemetry), `Strict` *refuses* everything that isn't already primitive data. Symbols are the one deliberate normalization – they become Strings, keys and values alike.

```ruby
Dex::Wire::Strict.call({ code: :ok, "n" => 1.5 })
# => { "code" => "ok", "n" => 1.5 }   (String keys throughout)

Dex::Wire::Strict.call({ at: Time.now })
# raises Dex::Wire::UnsafeValue – "Time values are not allowed. Convert it
# to a String first (e.g. value.iso8601) (at $.at)"
```

Rejected: models and arbitrary objects, `Time`/`Date`/`BigDecimal`, NaN/Infinity floats, non-String/Symbol hash keys, duplicate keys after stringification, cycles, nesting deeper than 64 levels. `UnsafeValue` carries `#path` so callers can name the offender without echoing the value.

Use for: output boundaries where coercion would hide a leak (Kiosk uses it on every value that leaves).

---

## Dex::Input – strict input preparation

Defends an input boundary before anything executes: strict key normalization, String/Symbol duplicate detection, unknown-key rejection, typed value-blind failures. Record IDs stay IDs – nothing is loaded, nothing executes.

```ruby
Dex::Input.prepare(Order::Place, hash, projection: %i[product quantity], values: :strict)
# => symbol-keyed hash with only the projected keys
# values: :strict normalizes every value through Wire::Strict; :raw passes through

Dex::Input.pagination(limit: raw_limit, offset: raw_offset,
  default_limit: 25, max_offset: 10_000)
# => { limit:, offset: } – bounds-checked; limit: is default AND max
# (unless max_limit: raises it); accepts Integer or numeric String
```

All failures raise `Dex::InvalidInput` (an `ArgumentError` subclass) carrying `path` and `expected`, never the value – messages are safe to relay to external callers.

Use for: hand-rolled external endpoints, custom dispatch layers (Kiosk dispatch is built on it).

---

## Dex::Instrumentation – pub/sub notifications

Subscribe to dexkit activity. Zero cost when no subscribers.

```ruby
Dex::Instrumentation.subscribe(:operation_finished) do |name, payload|
  # payload: { class:, execution_id:, outcome:, duration_ms: }
end

Dex::Instrumentation.subscribe(:event_published, :event_received) do |name, payload|
  # same block fires for both
end

Dex::Instrumentation.subscribe_all { |name, payload| ... }

Dex::Instrumentation.notify(:custom_event, key: "value")
Dex::Instrumentation.clear!   # tests
```

Built-in notification events:

| Event | Payload |
|---|---|
| `:operation_started` | `class:`, `execution_id:`, `trace_id:`, `params:` |
| `:operation_finished` | `class:`, `execution_id:`, `trace_id:`, `outcome:`, `duration_ms:`, `params:` |
| `:event_published` | `event:`, `trace_id:` |
| `:event_received` | `event:`, `origin:`, `trace_id:` |
| `:handler_started` | `class:`, `execution_id:`, `event_class:`, `event_id:` |
| `:handler_finished` | `class:`, `execution_id:`, `event_class:`, `event_id:`, `outcome:`, `duration_ms:` |
| `:handler_retrying` | `class:`, `event_class:`, `event_id:`, `attempt_number:`, `delay:`, `error:` |
| `:operation_denied` | `class:`, `phase:` (`:enqueue`/`:execute`), `execution_id:`, `trace_id:`, `action:`, `actor:` |
| `:kiosk_dispatch_started` | `dispatch_id:`, `kiosk:`, `item:`, `source:`, `trace_id:`, `actor:` |
| `:kiosk_dispatch_finished` | started payload + `outcome:` (Symbol: `:ok`/`:unknown`/`:invalid`/`:denied`/`:failed`/`:error`), `code:`, `duration:` (seconds) |
| `:kiosk_dispatch_failed` | `dispatch_id:`, `kiosk:`, `item:`, `error_class:`, `path:`, `trace_id:`, `actor:` |

On operation/handler events, `outcome:` is a `Dex::Ok`, `Dex::Err`, or raw `Exception`. Pattern-match to branch. `duration_ms` uses `CLOCK_MONOTONIC`.

Denial and kiosk payloads sit in a stricter safety tier: `actor:` is always the reduced identity `{ type:, id: }` – never the live principal, full descriptor, raw params, or serializer output. `:kiosk_dispatch_failed` is the only place a scrubbed dispatch failure surfaces (as `error_class:` + `path:`) – subscribe to it in production.

Subscribers run synchronously in registration order. A raising subscriber crashes the triggering operation – deliberate, so observers are loud, not silent.

Use for: custom logging, metrics, OpenTelemetry bridges, forwarding events to queues, `:event_published` → external systems.

---

## Identity – Dex.with_actor

The trusted fiber-local identity stack: on whose authority are we acting now. Separate from `Dex.with_context` (ambient values) and from `Dex::Trace` (history) – `Trace.restore` never installs authority.

```ruby
Dex.with_actor(current_user) { Order::Cancel.call(order: 42) }
Dex.with_actor({ type: :api_key, id: key.id }) { ... }   # hash actor
Dex.with_actor(user, request_id: req.id) { ... }         # extra JSON-safe metadata

Dex.principal        # live principal installed by the innermost with_actor, or nil
Dex.actor            # canonical frozen descriptor { type:, id:, ... }, or nil
Dex.system("cron")   # => { type: "system", id: "cron" } – descriptor for system actors
```

A principal is: an object with `#id` (descriptor derived as underscored class name + id), a Hash with at least `:type`, or an object implementing `#to_dex_actor`. Descriptors are validated JSON-safe and deep-frozen; extra metadata cannot override `type`/`id`. Nesting pushes; innermost wins. `Dex.with_actor(nil)` raises – to run without authority, don't wrap at all. No installed identity means a nil principal, which is NOT a pass: bridges and blocks see nil and decide.

---

## Authorization – the executor-owned checkpoint

`authorize` declarations on operations, enforced before the pipeline runs – no custom layer can precede or swallow the checkpoint. Dex owns when checks run; a *bridge* decides.

```ruby
class Order::Cancel < Dex::Operation
  prop :order, _Ref(Order, scope: :authorized)  # IDs resolve via the principal's scope
  authorize :order, to: :cancel                 # record-level bridge check
end

authorize                              # targetless; subject = class, derived action
authorize subject: Order, to: :cancel  # targetless, explicit subject
authorize { principal&.admin? }        # block – exactly true/false, no bridge needed
authorize false                        # explicit opt-out → stance :open
```

- Stances: `:undeclared` (no stance – internal calls work, kiosks refuse, preflight false), `:protected`, `:open`.
- Bridges: `config.authorize_with = Dex::Authorize::Pundit.new` / `Dex::Authorize::ActionPolicy.new` / any object with `allowed?(check)` (+ `scope(request)` for scoped refs); per-hierarchy `authorize_with` class DSL.
- Denial raises `Dex::NotAuthorized` from both `.call` and `.call!` – never an `Err`, not convertible by `rescue_from`. Carries `operation`, `action`, reduced `actor_descriptor`, `target_descriptor`.
- Misconfiguration (non-boolean bridge/block result, missing bridge, broken context provider) raises `Dex::Authorize::EvaluationError` – a failure to decide, distinct from denial.
- Scoped refs: unauthorized ID == nonexistent ID, publicly indistinguishable.
- Preflight: `Op.authorized?(**props)`, `Op.executable?(**props)` (stance + authorization + guards).

See OPERATION.md for the full section.

---

## Dex::Kiosk – the exposure boundary

A declared, validated, actor-aware set of operations and queries for an external caller population (AI agents, MCP servers, public APIs, CLIs). One return contract: `Kiosk.call` ALWAYS returns `Dex::Ok`/`Dex::Err`; everything unprojected collapses into four reserved codes (`:unknown_item`, `:invalid_params`, `:not_authorized`, `:dispatch_failed`).

```ruby
class AgentKiosk < Dex::Kiosk
  description "Customer support tools"

  operation Order::Place, as: "place_order", visible: true, params: :all,
    serialize: ->(o) { { "id" => o.id } }, errors: { out_of_stock: "Out of stock" }

  query Order::Query, as: "search_orders", visible: true, params: %i[status],
    scope: :authorized, subject: Order, serialize: ->(o) { { "id" => o.id } }

  explain true   # preflight item for agents
end

Dex.with_actor(user) do
  AgentKiosk.call("place_order", params: { "product" => 7, "quantity" => 2 })
  AgentKiosk.manifest   # actor-specific, visible items only, JSON Schema params
end
```

Every item declares visibility, input projection, output projection, and error projection explicitly – no defaults, all validated at declaration. Operations need an authorization stance. Rendering for RubyLLM: `Dex::Tool.for(AgentKiosk)` / `Dex::Tool.from(klass, **projection)`. Full DSL reference (items, `around_dispatch` interceptors, inheritance, concurrency contract): TOOL.md.

---

## Query.from_serialized – strict query boundary

Strict sibling of `from_params` for serialized boundaries (agents, APIs, MCP). Nothing is silently dropped: unknown keys, duplicate String/Symbol keys, unparseable values, and invalid sorts raise `Dex::InvalidInput` (path-carrying, value-blind). No `param_key` nesting, no blank-string leniency. Ref-backed and context-mapped props are rejected as unknown keys.

```ruby
UserSearch.from_serialized({ "role" => "admin", "sort" => "-name" }).resolve
UserSearch.from_serialized({ role: "admin" }, scope: current_team.users)
```

See QUERY.md for details. Kiosk query items dispatch through it.

---

## Dex::Event.reconstruct / Dex::Event.dispatch_received

```ruby
# Rebuild a frozen event instance from a serialized payload + metadata.
event = Dex::Event.reconstruct(Order::Placed, payload, metadata)
event = Dex::Event.reconstruct("Order::Placed", payload, metadata)  # by name

# Run handlers WITHOUT publish-side effects (no persistence,
# no :event_published). Use for events received from elsewhere.
Dex::Event.dispatch_received(event, origin: "orders")
```

`reconstruct` accepts:
- `payload`: String- or symbol-keyed hash of prop values (same shape as `event.props_to_h`). A prop under both a String and a Symbol key raises `ArgumentError`.
- `metadata`: String- or symbol-keyed hash with `id`, `timestamp`, `trace_id`, `caused_by_id`, `event_ancestry`.

Missing class name → `ArgumentError`. Missing timestamp → `ArgumentError`. Complex types (nested arrays, `BigDecimal`, `Date`, `_Ref`) round-trip via the standard coercion path.

`dispatch_received`:
- Honors `Dex::Event.suppress`.
- Emits `:event_received` (never `:event_published`).
- Stamps `event.metadata.origin_service` with `origin:` on the dispatched clone; input event unchanged.
- Runs handlers in their declared `mode :inline` / `mode :async`.

Use for: custom message-queue consumers, event replay tooling, snapshot restoration, "ingest-from-log" rebuilds.

---

## call_serialized on Operation and Func

Execute from a string- or symbol-keyed hash. Coerces declared props' values; skips keys that weren't provided, so ambient context and prop defaults still apply.

```ruby
Order::Place.call_serialized({ "customer" => 42, "product" => 7, "quantity" => 2 })
# => Ok / Err

Shipping::Estimate.call_serialized(cart: cart_hash, destination: "DE")
# Same coercion rules; ambient Dex::Trace / Dex.context still active.
```

Returns Ok/Err, same as `.call`. Invalid params raise `Literal::TypeError`, same as passing bad kwargs.

Use for: webhook endpoints, queue consumers, generic admin tooling, replay-from-log.

---

## Dex.configuration.service_name

```ruby
Dex.configure do |c|
  c.service_name = "orders"
end

Dex.configuration.service_name  # => "orders" (nil by default)
```

Validation: must be a non-empty `String`, or `nil` to reset. Other values raise `ArgumentError`.

Used by `Dex::Wire.execute` to populate `service:` in failed outcomes. Available generally for log context and multi-service trace correlation.

---

## Dex::Trace::Frame::External

Generic trace frame for "we crossed an opaque boundary" – webhooks, scheduled batches, third-party APIs.

```ruby
frame = Dex::Trace::Frame::External.new(
  id: Dex::Id.generate("ext_"),
  kind: "webhook",        # user-assigned string
  target: "stripe.charge", # user-assigned string
  duration_ms: nil          # populate after the wrapped call returns
)

Dex::Trace.with_frame(frame) do
  StripeApi.create_charge(amount: 1000)
end

Dex::Trace.to_s
# => "user:42 > Order::Charge(op_3kPm8N) > stripe.charge [webhook]"
```

Serializes and restores via `Trace.dump` / `Trace.restore`. Dispatches via `Frame.build(type: :external, ...)`. Fields: `id`, `kind`, `target`, `duration_ms`.

`with_frame(frame, trace_id: "tr_...")` – when no trace is active, auto-starts one seeded with the given id (continue a trace id carried by an incoming payload). Ignored when a trace is already running.

Use for: webhook entry points, scheduled job batches, third-party API call instrumentation.

---

## Worked example: forward events to a queue

```ruby
Dex::Instrumentation.subscribe(:event_published) do |_name, payload|
  event = payload[:event]
  next unless event.class.respond_to?(:_topic) && event.class._topic
  next if event.metadata.origin_service

  MyQueueAdapter.publish(
    topic: event.class._topic,
    payload: event.as_json,
    metadata: {
      origin: Dex.configuration.service_name,
      trace_id: event.trace_id
    }
  )
end
```

Dispatches after local persistence, before handlers run. Queue outages don't block the publisher.

## Worked example: consume from a queue

```ruby
MyQueueAdapter.subscribe(topics: topics) do |msg|
  event = Dex::Event.reconstruct(
    msg.event_class_name,
    msg.payload,
    msg.metadata
  )
  Dex::Event.dispatch_received(event, origin: msg.origin)
end
```

`dispatch_received` never emits `:event_published`, so the forward-to-queue subscriber above doesn't echo.

## Worked example: replay outcome from audit row

```ruby
row = AuditLog.find_by!(execution_id: "op_...")
outcome = Dex::Wire.decode(row.outcome_hash)

case outcome
in Dex::Ok[value]  then process(value)
in Dex::Err[error] then queue_retry(error)
end
```

## Worked example: OpenTelemetry bridge

```ruby
Dex::Instrumentation.subscribe(:operation_finished) do |_name, payload|
  start_time = Time.now - payload[:duration_ms] / 1000.0
  span = OTEL.tracer.start_span(
    payload[:class].name,
    attributes: {
      "dex.execution_id" => payload[:execution_id],
      "dex.trace_id" => payload[:trace_id],
      "dex.outcome" => payload[:outcome].class.name.split("::").last.downcase
    },
    start_timestamp: start_time
  )
  span.finish(end_timestamp: start_time + payload[:duration_ms] / 1000.0)
end
```

Emits a retroactive finished span for each completed operation.
