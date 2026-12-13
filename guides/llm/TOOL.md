# Dex::Kiosk + Dex::Tool – LLM Reference

Compact reference for AI coding agents. Full docs: https://dex.razorjack.net/tooling/kiosk and https://dex.razorjack.net/tool/ · Source: https://github.com/razorjack/dexkit

Reference only. Copy the relevant sections into your application's agent instructions manually. `rake dex:guides` does not install this guide.

---

## Overview

`Dex::Kiosk` is the exposure boundary: a declared, validated, actor-aware set of operations and queries exposed to a caller population – an AI agent, an MCP server, a public API, a CLI. It is framework-neutral. `Dex::Tool` is the RubyLLM renderer over a kiosk: `Dex::Tool.for(kiosk)` returns `RubyLLM::Tool` instances ready for `chat.with_tools(...)`.

`Dex::Tool` requires `gem "ruby_llm"` (lazy-loaded – only required when you call `Dex::Tool`). `Dex::Kiosk` itself has no extra dependency.

The old registry-wide renderers are GONE: `Dex::Tool.all`, `Dex::Tool.from_namespace`, and `Dex::Tool.explain_tool` no longer exist. Exposure is always an explicit kiosk declaration.

```ruby
class AgentKiosk < Dex::Kiosk
  description "Customer support tools"

  operation Order::Place, as: "place_order",
    visible: true, params: :all,
    serialize: ->(order) { { "id" => order.id, "status" => order.status } },
    errors: { out_of_stock: "Product is out of stock" }

  query Order::Query, as: "search_orders",
    visible: true, params: %i[status],
    scope: :authorized, subject: Order,
    serialize: ->(o) { { "id" => o.id, "status" => o.status } }

  explain true
end

AgentKiosk.call("place_order", params: { "product" => 7, "quantity" => 2 })
# => Dex::Ok | Dex::Err – always, no exceptions for dispatch conditions

Dex.with_actor(current_user) do
  chat = RubyLLM.chat.with_tools(*Dex::Tool.for(AgentKiosk))
  chat.ask("Place an order for product 7, quantity 2")
end
```

---

## The One-Return Contract

`Kiosk.call(name, params: {})` ALWAYS returns `Dex::Ok` or `Dex::Err`. It never raises for dispatch conditions and never leaks unprojected data. Everything that isn't a projected success or a projected business error collapses into four reserved protocol codes:

| Code | Meaning |
|---|---|
| `:unknown_item` | No such item, OR the item is invisible to this actor, OR the visibility check crashed – all three are indistinguishable |
| `:invalid_params` | Unknown key, duplicate String/Symbol key, unsafe value, type mismatch, pagination violation. Value-blind: the message names the path, never echoes the value |
| `:not_authorized` | The authorization checkpoint denied, or a scoped ref didn't resolve. Message is always `"Not authorized."` – unauthorized and nonexistent IDs are indistinguishable |
| `:dispatch_failed` | Anything else: uncaught exception, unprojected error code, serializer violation, `returns:` mismatch, interceptor misuse. Message is always `"Dispatch failed."`; the real error goes to instrumentation only |

Items may not project these four codes as business errors, and `Kiosk.error` may not declare them.

---

## Operation Items

```ruby
operation Order::Place,
  as: "place_order",                # external name (String)
  visible: true,                    # true | ->(principal) {} | :authorized | { subject:, to: }
  params: %i[product quantity note], # allowlist of prop names, or :all
  serialize: ->(order) { { "id" => order.id } },  # lambda or :value
  errors: { out_of_stock: "Product is out of stock" },  # projection, or :all
  returns: nil,                     # optional output type (anything with ===)
  annotations: nil,                 # optional JSON-safe metadata hash
  unscoped_refs: nil                # :allow to permit unscoped _Ref props (loud opt-out)
```

Everything is explicit – there are no defaults for `visible:`, `params:`, `serialize:`, or `errors:`. All validation happens at declaration time with prescriptive `ArgumentError`s: a kiosk that boots is a kiosk whose projections hold.

**Stance (required):** the operation must have an authorization stance. `authorize ...` declarations make it `:protected`; `authorize false` makes it `:open`. An operation with neither (`:undeclared`) is rejected at declaration – internal calls still work, but kiosks refuse it.

**`as:`** – the stable external name. Required on named kiosk classes (it's part of the projection). Anonymous kiosks (e.g. built by `Dex::Tool.from`) derive it from the class name: `Order::Place` → `"order_place"`.

**`visible:`** – per-actor existence, required:

- `true` – always listed and callable.
- `->(principal) { ... }` – lambda over the current principal (may be nil). Must return exactly true/false.
- `:authorized` – visible when the operation's *targetless* (class-level) authorize declarations pass for the current principal. Requires such a declaration; record-level checks can't run before params exist. Operations only.
- `{ subject: SomeClass, to: :action }` – an explicit class-level bridge check.

`:authorized` and `{ subject:, to: }` go through the operation evaluator's bridge rules: the bridge must return exactly `true`/`false`, a bridge must be configured, and declared `with:`/`namespace:` options must be supported by it. A violation is a `Dex::Authorize::EvaluationError`.

A visibility check that raises fails closed (invisible) – the error goes to `:kiosk_dispatch_failed` instrumentation only, because reporting it would reveal the name exists.

**`params:`** – the input projection. `:all` means every declared prop minus context-mapped ones. Rules, all enforced at declaration:

- Context-mapped props can never be projected (they carry ambient identity; external input must not supply them). With `:all` they're excluded automatically.
- Every required prop (no default, not nilable, not context-mapped) must be projected, or the item could never execute.
- Projecting an unscoped `_Ref` prop is rejected – external IDs would resolve through a global `Model.find`. Use `_Ref(Model, scope: :authorized)` or opt out loudly with `unscoped_refs: :allow`.

**`serialize:`** – the output projection: a lambda over the success value, or `:value` to pass it through. Either way, the result must survive `Dex::Wire::Strict` (JSON-primitive data only – no models, no `Time`, no `BigDecimal`); a violation is `:dispatch_failed`, never a leak.

**`errors:`** – the public error projection. Runtime `error!` messages and details are NEVER exposed by default:

```ruby
errors: {
  out_of_stock: "Product is out of stock",              # static public message
  payment_failed: {                                     # message + projected details
    message: "Payment failed",
    details: ->(d) { d.slice(:decline_code) }           # runs on runtime details
  }
}
errors: :all   # project every cataloged code using its declared static message
               # (`error :code, "msg"`); codes without one unambiguous static
               # message are rejected at declaration
```

An `Err` whose code has no projection becomes `:dispatch_failed`. Projected `details:` lambdas run on the runtime details and their output passes `Wire::Strict`.

**`returns:`** – optional belt-and-braces output type (any object implementing `===`, e.g. `Dex::Operation._Hash(String, String)` – Literal helpers aren't in scope inside a kiosk body). Checked against the strict-serialized value; a mismatch is `:dispatch_failed`.

**`annotations:`** – JSON-safe hash, deep-frozen; appears in the manifest and in interceptor records. (Class-level `annotate` metadata on the operation does NOT auto-enter manifests – kiosk items declare their own.)

### Operation dispatch order

visibility → stance check → input preparation (`Dex::Input`, strict) → interceptors → coercion + instantiation (scoped refs resolve here, under the current principal) → `call` (the authorization checkpoint runs inside) → outcome projection.

- `Dex::NotAuthorized` and scoped-ref misses → `Err(:not_authorized)`.
- `Dex::InvalidInput` → `Err(:invalid_params)` (path-carrying, value-blind).
- `Literal::TypeError` → `Err(:invalid_params)` with a generic message (Literal echoes values; the message is scrubbed entirely).
- Any other exception → `Err(:dispatch_failed)`.

---

## Query Items

```ruby
query Order::Query,
  as: "search_orders",
  visible: true,                    # true | lambda | { subject:, to: } (:authorized is operations-only)
  params: %i[status],               # exposable query props, or :all
  serialize: ->(record) { { "id" => record.id } },  # per record; lambda or :value
  scope: :authorized,               # REQUIRED: :authorized (with subject:) or a lambda
  subject: Order,                   # model class for the bridge's scope request
  to: :index,                       # scope request action (default :index)
  only_sorts: %i[created_at],       # allowlist of declared sorts (default: all)
  limit: 25,                        # default AND max page size (default 25)
  max_offset: 10_000,               # offset ceiling (default 10_000)
  total: true,                      # count total for the envelope (default true)
  returns: Dex::Operation._Hash(String, String),  # optional per-record output type
  annotations: nil,
  scope_name: nil, scope_type: nil, # bridge scope options (capability-validated)
  with: nil, namespace: nil         # explicit policy / lookup namespace
```

- The query class must have a class-level `scope { Model.all }` block – the item's `scope:` **narrows** it (intersected with the final relation, after filters and sort), it does not replace it. Queries never run unscoped.
- `scope: :authorized` asks the bridge for the principal's relation (`bridge.scope(request)`); requires an explicit `subject:`. A lambda takes zero args or the principal: `scope: ->(principal) { principal.orders }`.
- The scope provider (bridge or lambda) must return a relation/criteria. `nil`, `false`, or any non-relation is `:dispatch_failed` – never an unscoped query. Return `Model.none` to authorize zero rows (a valid `Ok` with empty `records`). `records` and `total` both come from the final relation intersected with the authorized scope, so custom filter/sort blocks cannot return rows outside it.
- `params:` may only name exposable query props – ref-backed and context-mapped props are never external input.
- External callers additionally get `sort`, `limit`, `offset` params automatically. `only_sorts:` restricts which declared sorts are accepted; an out-of-projection sort is `:invalid_params`.
- `limit:` is both the default and the maximum page size; exceeding it (or `max_offset:`) is `:invalid_params`.
- Input flows through `Query.from_serialized` – strict, nothing silently dropped (see QUERY.md).
- A failing count (with `total: true`) is `:dispatch_failed`, never a silent nil.

**Fixed result envelope:**

```ruby
Dex::Ok(
  "records" => [ ...serialized records... ],
  "total"   => 42,     # nil when total: false
  "limit"   => 25,
  "offset"  => 0
)
```

Each record passes `serialize:` → `Wire::Strict` → `returns:` (if declared).

---

## Kiosk-Level DSL

```ruby
class AgentKiosk < Dex::Kiosk
  description "Customer support tools"     # appears in the manifest

  error :rate_limited, "Try again later"   # kiosk-level public code (for interceptors)

  around_dispatch do |dispatch, &execute|  # interception primitive
    execute.call
  end

  explain true                             # adds the reserved "explain" item

  remove "search_orders"                   # revoke an inherited (or own) item
end
```

**`error code, message`** – declares a kiosk-level public error code with a static message. These are the ONLY codes interceptors may short-circuit with. Reserved protocol codes are rejected.

**`explain true`** – adds a reserved `"explain"` item (name collision with an existing item raises). See below.

**`remove "name"`** – revokes an item by external name; unknown names raise.

**Inheritance:** subclasses inherit items, kiosk errors, interceptors, and the explain setting. Redeclaring an external name in a subclass overrides the parent item in place; `remove` revokes it. The parent is never affected. Duplicate external names within one class raise.

**Runtime API:**

```ruby
AgentKiosk.call("place_order", params: { "quantity" => 2 })  # => Ok | Err
AgentKiosk.manifest   # actor-specific manifest (visible items only), string keys
AgentKiosk.items      # unfiltered developer introspection (Item structs)
Dex::Kiosk.registry   # named kiosk subclasses
```

---

## around_dispatch (Interceptors)

Runs between input preparation and execution, on prepared canonical external data – IDs, never loaded models. Use for rate limiting, quotas, caching, audit.

```ruby
around_dispatch do |dispatch, &execute|
  if RateLimiter.exceeded?(dispatch.actor_identity)
    next Dex::Err.new(Dex::Error.new(:rate_limited, "Try again later"))
  end

  execute.call
end
```

`dispatch` is a frozen record:

| Field | Contents |
|---|---|
| `kiosk` | the kiosk class |
| `item_name` | external name (String) |
| `source` | the operation/query class |
| `params` | prepared external params – deep-frozen, canonical IDs, never models |
| `actor_identity` | reduced identity `{ type:, id: }` or nil |
| `annotations` | the item's annotations |

Rules (violations become `:dispatch_failed`, real error to instrumentation):

- **Pass-through:** call `execute.call` once and return its outcome.
- **Short-circuit Err:** only kiosk-declared codes (`error :code, "msg"`). The outcome is rebuilt from the declared static message – an interceptor's runtime message/details never cross the boundary.
- **Short-circuit Ok:** the value passes the same output protection as normal dispatch (`Wire::Strict` + `returns:`).
- Returning anything that isn't `Dex::Ok`/`Dex::Err`, or raising, is `:dispatch_failed`.
- The continuation (`execute`) is single-use, bound to the dispatching thread AND fiber, and expires when the interceptor returns. Calling it twice, from another thread/fiber, or after return raises `Dex::Authorize::EvaluationError`.
- Interceptors nest parent-first outermost across inheritance, and run before any record is loaded.

---

## The Explain Item

`explain true` exposes a preflight item. The LLM calls `explain` with `{ "name" => "place_order", "params" => { ... } }`:

```ruby
# Operation target:
{ "item" => "place_order", "kind" => "operation",
  "authorized" => true, "callable" => true, "executable" => true,
  "guards" => [{ "name" => "sufficient_stock", "passed" => true }] }

# Query target:
{ "item" => "search_orders", "kind" => "query", "executable" => true }
```

- `authorized` – authorization checks pass for the current principal with these params. `callable` – guards pass. `executable` – both.
- Guards are evaluated and reported only when `authorized` is true. Any denial returns `authorized: false, callable: false, executable: false, guards: []` – a caller who may not run the item learns nothing about business state.
- Query target: `executable` is true when a call with these params would run – input valid (props, `sort`, `limit`, `offset`) and the authorized scope available. The query is built, never loaded.
- Unknown, invisible, and explain-itself targets converge on `Err(:unknown_item)` – the same scrubbed branch as dispatch.
- Not an oracle: invalid params, an unresolvable scoped ref, and a failed check all yield the same denial shape.

---

## Manifest

`kiosk.manifest` builds the actor-specific listing: visible items only, never cached (visibility is a per-principal answer), everything passed through `Wire::Strict` (string keys throughout).

```ruby
{ "kiosk" => "AgentKiosk", "description" => "Customer support tools",
  "items" => [
    { "name" => "place_order", "kind" => "operation",
      "description" => "Place a new order for a customer",   # operation's description
      "params" => { "type" => "object", "properties" => { ... }, "required" => [...] },
      "returns" => { ... },                                  # only when returns: declared
      "errors" => [{ "code" => "out_of_stock", "message" => "Product is out of stock" }],
      "annotations" => { ... } },
    { "name" => "search_orders", "kind" => "query",
      "params" => { ... },   # includes sort/limit/offset with bounds in descriptions
      "returns" => { ... } } # records/total/limit/offset envelope schema
  ] }
```

Param schemas are derived from the projection – only projected props appear, with `desc:` prop descriptions.

---

## Dex::Tool

### Tool.for(kiosk)

```ruby
tools = Dex.with_actor(user) { Dex::Tool.for(AgentKiosk) }
chat = RubyLLM.chat.with_tools(*tools)
```

Renders the kiosk's visible items – including the explain item – as `RubyLLM::Tool` instances. Because the rendered set reflects *this* actor's visibility, re-render when switching actors; `execute` re-checks visibility and authorization at execution time regardless (nothing is captured at render time).

Per tool:

- `name` – the external item name (`"place_order"`).
- `description` – the item's description plus `"Errors: code (message), ..."` when errors are projected.
- `params_schema` – the manifest's params JSON Schema.
- `execute(**params)` – delegates to `kiosk.call(name, params: params)`. `Ok` returns the value; `Err` returns `{ "error" => code, "message" => ..., "details" => ... }` (details omitted when nil).

### Tool.from(klass, **projection)

Builds a single-item anonymous, unregistered kiosk around one operation or query and renders one tool. Takes the full item projection and cannot express anything kiosk validation would reject:

```ruby
tool = Dex::Tool.from(Order::Place,
  visible: true, params: :all,
  serialize: ->(order) { { "id" => order.id } },
  errors: :all)

search = Dex::Tool.from(Order::Query,
  visible: true, params: :all,
  scope: ->(principal) { principal.orders },
  serialize: ->(o) { { "id" => o.id } })
```

Returns `nil` when `visible:` hides the item from the current principal (rendered from the actor-specific manifest, like `Tool.for`) – `.compact` a list built with conditional visibility.

The external name derives from the class name (`Order::Place` → `"order_place"`). All item rules apply: stance required, `visible:`/`params:`/`serialize:` required, unscoped refs rejected, etc.

---

## Identity & Concurrency Contract

Identity is installed with `Dex.with_actor(principal) { ... }` and is **fiber-local**.

- RubyLLM's default sequential tool execution runs inside the caller's `Dex.with_actor` block and works as-is.
- Concurrent tool execution (threads/fibers) does NOT inherit fiber-locals – each concurrent execution context must install `Dex.with_actor` (and any `Dex.with_context`) explicitly, or calls fail closed as unauthenticated.
- No principal is not a bypass: visibility lambdas see nil, bridges see nil, `:protected` operations deny.

```ruby
# A pooled executor thread has no identity – install it per execution:
Thread.new do
  Dex.with_actor(user) { tool.execute(**params) }
end
```

`Dex.with_context(...)` still supplies ambient values for context-mapped props; those props are never part of any kiosk projection, so the LLM neither sees nor supplies them.

---

## Instrumentation

Every dispatch emits `:kiosk_dispatch_started` / `:kiosk_dispatch_finished` (`outcome:` is a classification Symbol – `:ok`, `:unknown`, `:invalid`, `:denied`, `:failed`, `:error` – plus `code:` and `duration:` in seconds). Internal errors that were scrubbed into `:dispatch_failed` surface on `:kiosk_dispatch_failed` with `error_class:` and `path:` – subscribe to it in production; it's the only place the real failure appears. Payloads carry only the reduced actor identity `{ type:, id: }`.

---

**End of reference.**
