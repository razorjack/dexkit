# Integrating dexkit with other services

Use [these APIs](https://dex.razorjack.net/tooling/integration) to validate incoming data, exchange results, observe calls or consume events.

## Encoding outcomes with Dex::Wire

`execute` captures the result of a block. Use `encode` directly when you already have `Ok` or `Err`.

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
Dex::Wire.decode(failed_response)  # raises Dex::Wire::FailedOutcome
Dex::Wire.decode(denied_response)  # raises Dex::NotAuthorized
Dex::Wire.decode(status: "not_found", key: "x")    # raises Dex::Wire::NotFound
Dex::Wire.decode(status: "weird")  # raises Dex::Wire::MalformedResponse
```

`FailedOutcome` carries `service`, `operation`, `exception_class`, `exception_message`, `trace_id`. `NotFound` carries `key`. Both string and symbol keys decode. `service` and `operation` are nil-safe.

`execute` encodes `Dex::NotAuthorized` with `status: "denied"`. `decode` raises the reconstructed denial. A kiosk converts a denial to `Err(:not_authorized)`, which encodes as a business error.

---

## Checking output with Dex::Wire::Strict

Use strict validation for a serializer that should produce JSON values. Symbols become strings. Unknown objects raise instead of being converted by `as_json` or `to_s`.

```ruby
Dex::Wire::Strict.call({ code: :ok, "n" => 1.5 })
# => { "code" => "ok", "n" => 1.5 }   (String keys throughout)

Dex::Wire::Strict.call({ at: Time.now })
# raises Dex::Wire::UnsafeValue – "Time values are not allowed. Convert it
# to a String first (e.g. value.iso8601) (at $.at)"
```

Rejected: models and arbitrary objects, `Time`/`Date`/`BigDecimal`, NaN/Infinity floats, non-String/Symbol hash keys, duplicate keys after stringification, cycles, nesting deeper than 64 levels. `UnsafeValue` carries `#path` so callers can name the offender without echoing the value.

Kiosks check results, public error details and manifests this way.

---

## Preparing arguments with Dex::Input

Pass permitted names in `projection:`. Dex normalizes keys to symbols, rejects unknown or duplicate keys and leaves missing keys absent so defaults and context still apply.

```ruby
Dex::Input.prepare(Order::Place, hash, projection: %i[product quantity], values: :strict)
# => symbol-keyed hash with only the projected keys
# values: :strict normalizes every value through Wire::Strict; :raw passes through

Dex::Input.pagination(limit: raw_limit, offset: raw_offset,
  default_limit: 25, max_offset: 10_000)
# => { limit:, offset: } – bounds-checked; limit: is default AND max
# (unless max_limit: raises it); accepts Integer or numeric String
```

`Dex::InvalidInput` inherits from `ArgumentError`. Its `path` and `expected` fields identify the location and expected type. The rejected value is omitted.

---

## Dex::Instrumentation – pub/sub notifications

Use `subscribe` for a particular notification or `subscribe_all` for every event.

```ruby
Dex::Instrumentation.subscribe(:operation_finished) do |name, payload|
  # payload: { class:, execution_id:, outcome:, duration_ms: }
end

Dex::Instrumentation.subscribe(:event_published, :event_received) do |name, payload|
  # same block fires for both
end

Dex::Instrumentation.subscribe_all { |name, payload| count_event(name) }

Dex::Instrumentation.notify(:custom_event, key: "value")
Dex::Instrumentation.clear!   # tests
```

Built-in notification events:

| Event | Payload |
|---|---|
| `:operation_started` | `class:`, `execution_id:`, `trace_id:`, `params:` |
| `:operation_finished` | `class:`, `execution_id:`, `trace_id:`, `outcome:`, `duration_ms:`, `params:` |
| `:operation_retrying` | `class:`, `execution_id:`, `attempt_number:`, `delay:`, `error:` |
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

Denial and kiosk notifications include only the actor's type and ID. Check exception messages and other payloads for sensitive values before logging.

Subscribers run synchronously in registration order. A subscriber can delay the caller or interrupt its work by raising. Handle reporting errors in the subscriber when the caller should continue.

---

## Identity – Dex.with_actor

Set the principal in the current fiber with `Dex.with_actor`. `Dex.with_context` supplies default arguments, and `Dex::Trace` records history. Restoring a trace alone leaves the current principal unchanged.

```ruby
Dex.with_actor(current_user) { Order::Cancel.call(order: 42) }
Dex.with_actor({ type: :api_key, id: key.id }) { dispatch_request }   # hash actor
Dex.with_actor(user, request_id: req.id) { dispatch_request }         # extra JSON-safe metadata

Dex.principal        # live principal installed by the innermost with_actor, or nil
Dex.actor            # frozen descriptor { type:, id:, ... }, or nil
Dex.system("cron")   # => { type: "system", id: "cron" } – descriptor for system actors
```

Supply a named object with an ID, a hash with `:type` or an object implementing `to_dex_actor`. Dex freezes the descriptor. Additional metadata cannot replace `type` or `id`. Nested blocks use the innermost principal. `Dex.with_actor(nil)` raises. When there is no principal, the policy receives `nil` and decides.

---

## Authorization

Dex evaluates `authorize` declarations before the operation pipeline. Permission checks run before guards and the operation's own transaction.

```ruby
class Order::Cancel < Dex::Operation
  prop :order, _Ref(Order, scope: :authorized)  # IDs resolve via the principal's scope
  authorize :order, to: :cancel                 # record-level bridge check
end

authorize                              # targetless; subject = class, derived action
authorize subject: Order, to: :cancel  # targetless, explicit subject
authorize { principal&.admin? == true } # must return true or false
authorize false                        # explicit opt-out → stance :open
```

- Direct calls can run an undeclared operation, but kiosks reject it. Declare checks to protect it or use `authorize false` to allow it explicitly.
- Bridges: `config.authorize_with = Dex::Authorize::Pundit.new` / `Dex::Authorize::ActionPolicy.new` / any object with `allowed?(check)` (+ `scope(request)` for scoped refs); per-hierarchy `authorize_with` class DSL.
- Denial raises `Dex::NotAuthorized` from both `.call` and `.call!` – never an `Err`, not convertible by `rescue_from`. Carries `operation`, `action`, reduced `actor_descriptor`, `target_descriptor`.
- Misconfiguration (non-boolean bridge/block result, missing bridge, broken context provider) raises `Dex::Authorize::EvaluationError` – a failure to decide, distinct from denial.
- Scoped refs: unauthorized ID == nonexistent ID, publicly indistinguishable.
- Preflight: `Op.authorized?(**props)`, `Op.executable?(**props)` (stance + authorization + guards).

See OPERATION.md for the full section.

---

## Publishing a list of operations and queries

Specify each public item on a `Dex::Kiosk`. `call` returns `Ok` or `Err`. The reserved codes are `:unknown_item`, `:invalid_params`, `:not_authorized` and `:dispatch_failed`.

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

## Query.from_serialized

Build a query from a flat hash. Invalid filters raise `Dex::InvalidInput` with the field path. Pass an authorized scope separately.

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

Missing metadata, invalid props or an unknown event class raise `ArgumentError`.

`dispatch_received` has these effects.
- Honors `Dex::Event.suppress`.
- Emits `:event_received` (never `:event_published`).
- Stamps `event.metadata.origin_service` with `origin:` on the dispatched clone; input event unchanged.
- Runs handlers in their declared `mode :inline` / `mode :async`.

---

## call_serialized on Operation and Func

Pass a string- or symbol-keyed hash to convert values to the declared prop types.

```ruby
Order::Place.call_serialized({ "customer" => 42, "product" => 7, "quantity" => 2 })
# => Ok / Err

Shipping::Estimate.call_serialized(cart: cart_hash, destination: "DE")
# Same coercion rules; ambient Dex::Trace / Dex.context still active.
```

`call_serialized` returns `Ok` or `Err`. `call_serialized!` returns the value or raises a business error. Invalid keys and conversion failures can raise `Dex::InvalidInput`. Constructor type failures can raise `Literal::TypeError`.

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

Add a frame for a third-party call, a webhook delivery or a scheduled batch.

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

## Forwarding events to a queue

```ruby
# Subscribe once at boot.
Dex::Instrumentation.subscribe(:event_published) do |_name, payload|
  event = payload[:event]
  next unless event.class.respond_to?(:topic)
  next if event.metadata.origin_service  # don't echo received events

  MyQueueAdapter.publish(
    topic: event.class.topic,
    payload: event.props_to_h,
    metadata: event.metadata.as_json,
    origin: Dex.configuration.service_name
  )
end
```

This example uses a `topic` method on the event classes you want to forward. The subscriber runs synchronously after the local storage attempt and before handlers run. A slow queue delays publication. If `publish` raises, the exception can interrupt dispatch. When delivery must survive a queue outage, consider storing the outgoing message in the same transaction as the change and forwarding it from a worker.

## Reading events from a queue

```ruby
topics = { "orders.placed" => Order::Placed }
MyQueueAdapter.subscribe(topics: topics.keys) do |msg|
  event_class = topics.fetch(msg.topic)
  event = Dex::Event.reconstruct(event_class, msg.payload, msg.metadata)
  Dex::Event.dispatch_received(event, origin: msg.origin)
end
```

Map each topic to an allowed class. `dispatch_received` runs local subscribers and emits `:event_received`, so the forwarding subscriber above won't publish the message again. Handlers can read `metadata.origin_service`.

## Reading a saved operation result

```ruby
row = AuditLog.find_by!(execution_id: "op_...")
include Dex::Match

outcome = Dex::Wire.decode(row.outcome_hash)

case outcome
in Ok[value]  then puts "Returned: #{value}"
in Err[error] then puts "Failed: #{error.code} – #{error.message}"
end
```

`Wire.decode` returns `Ok` or `Err` for business outcomes. A stored exception raises `Dex::Wire::FailedOutcome` and a denial raises `Dex::NotAuthorized`.

## Reporting timings to OpenTelemetry

```ruby
Dex::Instrumentation.subscribe(:operation_finished) do |_name, payload|
  duration_ns = (payload[:duration_ms] * 1_000_000).to_i
  start_time = Time.now - payload[:duration_ms] / 1000.0

  span = tracer.start_span(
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

`:operation_finished` runs after the operation returns or raises. Use the reported duration to describe the completed span. Keep the subscriber short because it runs in the caller's thread.
