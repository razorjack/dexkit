---
description: Dex::Kiosk – an actor-aware collection of operations and queries exposed across an external boundary, with per-item projections and one Ok/Err return contract.
---

# Kiosk

A kiosk is an actor-aware collection of operations and queries that can be safely invoked across an external boundary – an AI agent, an MCP server, a public API, a CLI. It is the *sole* exposure boundary, with exactly one return contract: `Kiosk.call` always returns `Dex::Ok` or `Dex::Err`. Every item carries an explicit projection of its inputs, outputs, visibility, and errors, and the kiosk is framework-neutral – rendering (RubyLLM tools, MCP, HTTP) lives in adapters like [`Dex::Tool`](/tool/).

Think of a physical kiosk: a curated menu of things you can do, offered to walk-up callers you don't fully trust, with the till locked in the back. The `manifest` is the menu, `call` is the counter, and everything dangerous stays behind the projection.

In the docs, a kiosk sits with Wire and Instrumentation as an exposure/integration primitive – not alongside the domain primitives (Operation, Event, Query, Form, Func).

## The DSL

```ruby
class AgentKiosk < Dex::Kiosk
  description "Support agent tools"

  error :rate_limited, "Try again later"      # kiosk-level public codes (for interceptors)

  operation Order::Cancel,
    as: "cancel_order",
    visible: :authorized,                      # requires a targetless authorize declaration
    params: %i[order reason],
    serialize: ->(r) { r.slice(:id, :status) },
    errors: { out_of_stock: "Out of stock" },
    returns: _Hash(String, _Any)               # Dex/Literal types, not JSON Schema

  query Order::Query,
    as: "search_orders",
    visible: { subject: Order, to: :index },
    scope: :authorized, subject: Order, to: :index,
    params: %i[status created_after],
    only_sorts: %i[created_at],
    limit: 50, max_offset: 5_000,
    serialize: ->(r) { r.as_json(only: %i[id status total]) }

  explain true
end
```

A kiosk is a class, inheritable and introspectable; defining one performs no I/O. `as:` is required on named kiosk classes – the stable external name is part of the projection. Everything is validated at boot: a kiosk that loads is a kiosk whose projections hold.

## Every item declares a full projection

| Option | Applies to | Semantics |
|---|---|---|
| `as:` | both | Required on named kiosks; the stable external name |
| `visible:` | both | **Required.** See [below](#visibility) |
| `params:` | both | **Required.** Operation: an allowlist of prop names or `:all` (context-mapped props excluded unconditionally). Query: the complete external input projection |
| `serialize:` | both | **Required.** A lambda or `:value`; output passes `Wire::Strict`. Query serializers are per-record; the envelope is fixed |
| `errors:` | operation | **Required.** Public error projection – see [below](#error-projection) |
| `returns:` | both | Optional Dex/Literal type (`_Hash`, `success`-style types), not JSON Schema. Validated at runtime; the manifest schema is derived from it. Query `returns:` validates each serialized record; the manifest wraps it in the pagination envelope |
| `annotations:` | both | Item-level manifest metadata (class `annotate` never auto-enters manifests) |
| `scope:`, `subject:`, `to:` | query | **Required**: `:authorized` (bridge scope, `purpose: :query`, `to:` defaults `:index`, explicit `subject:`; `scope_name:`/`scope_type:`/`with:`/`namespace:` pass through, capability-checked) or a lambda |
| `total: false` | query | Skip counting; otherwise a count failure is a failure, never a silent `total: nil` |
| `limit:`, `max_offset:`, `only_sorts:` | query | Bounded pagination and sort projection |
| `unscoped_refs: :allow` | operation | A loud, greppable escape hatch for exposing an unscoped `_Ref` |

### Query scopes

A query item's `scope:` decides which rows the caller may see, and Dex holds the result to it:

- The scope provider – the bridge for `scope: :authorized`, or your lambda – must return a relation or criteria. `nil`, `false`, or anything else is `dispatch_failed`, never an unscoped query. A policy scope with a missing branch fails loudly instead of returning every row.
- An empty scope (`Order.none`) is a valid answer: `Ok` with no records.
- Dex intersects the authorized scope with the query's final relation, after filters and sort. `records` and `total` both come from that relation, so a custom filter or sort block cannot return rows outside the authorized scope.

### Visibility

`visible:` is required, with coherent forms only:

- `visible: true` – intentionally discoverable. Discovery only; execution authorization still runs.
- `visible: ->(principal) { ... }` – an application rule; must return exactly `true` / `false`.
- `visible: :authorized` – **operations only**, and only when the operation has a **targetless** `authorize` declaration (`authorize` or `authorize subject: X, to: :y`). Record-level declarations cannot be evaluated before params exist, so boot rejects this form without a targetless declaration. Rejected for queries.
- `visible: { subject: Order, to: :index }` – an explicit bridge check.

`visible: :authorized` runs the operation's targetless checks through the same evaluator as execution, so the manifest and `call` cannot disagree about them. Both bridge forms require an exact `true` / `false` from the bridge, a configured bridge, and options the bridge supports.

A visibility check that raises or returns a non-boolean **fails closed** – the item is omitted from the manifest, or reported `unknown_item` on dispatch, and the real error goes to instrumentation. A dispatch-time visibility failure never maps to `dispatch_failed`; that would reveal the name exists.

### Error projection

Runtime `error!` messages and arbitrary details are never exposed by default:

```ruby
operation Order::Place, as: "place_order",
  visible: :authorized, params: %i[product quantity], serialize: :value,
  errors: {
    out_of_stock: "Out of stock",
    payment_failed: { message: "Payment could not be completed",
                      details: ->(d) { d.slice(:decline_code) } }
  }
```

Built on [`contract.error_definitions`](/operation/errors) (the complete catalog, including `rescue_from as:` codes). `errors: :all` is a loud opt-in that raises at declaration unless every catalog code has one unambiguous static message.

Four codes are **reserved protocol codes**: `unknown_item`, `invalid_params`, `not_authorized`, `dispatch_failed`. Collisions are rejected only at kiosk boundaries (kiosk `error` declarations, item projections). Internal operations may declare any codes they like, including `:invalid_params` – banning them everywhere would violate "unobtrusive inside". An unprojected or undeclared operation code becomes `dispatch_failed`, instrumented.

## One return contract

`Operation.call` raises `Dex::NotAuthorized`; **`Kiosk.call` always returns `Ok` or `Err`**:

| Condition | Result |
|---|---|
| Unknown name, invisible item, or visibility-check failure | `Err(:unknown_item)` – one converged branch |
| Input outside the projection, coercion failure, a missing required projected param, invalid sort/limit/offset | `Err(:invalid_params)` – path and expected type, never values |
| Denial (any phase) | `Err(:not_authorized)` |
| Projected business error | `Err(code)` with the projected message/details |
| Unprojected code, serializer/`returns:` violation, interceptor misbehavior, any exception | `Err(:dispatch_failed)` + narrow instrumentation |
| Success | `Ok(projected value)` |

Renderers only translate. Unknown, invisible, and visibility-failure deliberately converge on one scrubbed branch (a control-flow guarantee), so a caller cannot tell a name it may not see from a name that does not exist.

## Dispatch order

```ruby
AgentKiosk.manifest              # visible items only – actor-specific, never cached
AgentKiosk.call(name, params:)   # ALWAYS Dex::Ok or Dex::Err
AgentKiosk.items                 # unfiltered developer introspection
```

1. Resolve the candidate by name in the static item table.
2. Evaluate that item's visibility only. Unknown, invisible, and visibility-failure converge on the scrubbed `Err(:unknown_item)`.
3. Verify the stance (the execution evaluator itself is executor-owned – see [Authorization](/operation/authorization)).
4. Prepare input via `Dex::Input.prepare` – strict, value-blind, no coercion side effects; pagination bounds checked.
5. Run interceptors on the prepared external data, then execute inside the continuation – scoped resolution, construction, the evaluator, guards, pipeline.
6. Project the outcome: `serialize:` → `Wire::Strict` → `returns:` validation → error projection. Query results use the per-record serializer and a fixed `{ records:, total:, limit:, offset: }` envelope.

## `around_dispatch`

The interception primitive – rate limiting, approval gates, audit – runs between input preparation and execution:

```ruby
class AgentKiosk < Dex::Kiosk
  error :rate_limited, "Try again later"

  around_dispatch do |dispatch, &execute|
    next Dex::Err.new(Dex::Error.new(:rate_limited), source: dispatch.source) \
      if RateLimiter.exceeded?(dispatch.actor_identity)

    execute.call
  end
end
```

- `dispatch` is a frozen `Data` of deep-frozen copies: the external name, **prepared params (canonical external data – IDs, not loaded models)**, reduced actor identity, item annotations, and source class. An interceptor observes IDs; scoped resolution and construction happen only inside the continuation, so a rate limit or approval gate runs before any record is touched or any policy scope is evaluated.
- The continuation is single-use, **expires when the interceptor returns** (a captured `execute` cannot fire later), and is **bound to the creating thread and fiber** – invoking it from any other execution context raises.
- An interceptor must return exactly `Ok` or `Err`; anything else, and any raised exception, follows the generic `dispatch_failed` path. Short-circuit codes must be kiosk-declared with `error`, and interceptor `Ok` values / `Err` codes pass the same output protection as normal dispatch (strict projection, `returns:` validation, and the declared static message – never the interceptor's own runtime message or details).
- Interceptors nest parent-first, outermost.

## Instrumentation

Every dispatch emits `:kiosk_dispatch_started` and `:kiosk_dispatch_finished` (and `:kiosk_dispatch_failed` for generic failures). Payloads carry the dispatch id, kiosk and item names, source class name, duration, a scrubbed outcome classification, trace id, and the reduced actor identity `{ type, id }` – never live principals, raw params, serializer output, unprojected details, or full descriptors. Successful reads finally have an audit signal. See [Instrumentation](/tooling/instrumentation).

## Inheritance

Items copy to subclasses; override in place by external name; `remove "cancel_order"` revokes (an unknown name raises). Interceptors nest parent-first outermost, and kiosk `error` declarations inherit and merge.

## The explain item

`explain true` adds a reserved `"explain"` item, dispatched like any other – protocol-neutral, same name lookup, same scoped-ref resolution (so it is **not** an oracle: unauthorized and nonexistent refs are indistinguishable through explain too). It reports `authorized`, `callable`, `executable`, and guard results for a candidate operation.

Explain stops at the first thing that would stop the call. Guards describe business state, so Dex evaluates and reports them only when authorization passes – invalid params, an unresolved scoped ref, and a failed check all return the same answer:

```ruby
{ "item" => "cancel_order", "kind" => "operation",
  "authorized" => false, "callable" => false,
  "executable" => false, "guards" => [] }
```

For a query, `executable` is true when a call with those params would run: the input is valid and the authorized scope is available. Dex builds the query the way dispatch does and never loads it.

## What stays out of core

These are recipes built on the primitives above, not shipped features:

| Recipe | Built on |
|---|---|
| MCP server adapter | `manifest` → `tools/list`, `call` → `tools/call` |
| Generic API endpoint | `POST /ops/:name` → `Dex.with_actor(api_key) { Kiosk.call(...) }` → `Wire.encode` |
| CLI dispatcher | The same loop under `Dex.with_actor(Dex.system("cli"))` |
| Human approval gate | `around_dispatch` on destructive-annotated items → your own approval store |
| Per-actor rate limiting | `around_dispatch` + a counter store + a declared kiosk `error` |
| Agent audit trail | Recording recipe + `:operation_denied` / `:kiosk_dispatch_*` subscriptions |
