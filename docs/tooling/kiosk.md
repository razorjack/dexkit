---
description: "Dex::Kiosk lists operations and queries for a caller, checks the submitted arguments and returns a public result or error."
---

# Kiosk

A support assistant might need to search orders and cancel one without seeing payment details. Define those two actions on a `Dex::Kiosk`. Use `manifest` to list the items visible to the current principal and `call` to run one. An HTTP controller, CLI or [RubyLLM tool](/tool/) can use the same kiosk.

## Defining a kiosk

```ruby
class AgentKiosk < Dex::Kiosk
  description "Support agent tools"

  error :rate_limited, "Try again later"      # kiosk-level public codes (for interceptors)

  operation Order::Cancel,
    as: "cancel_order",
    visible: :authorized,                      # requires a check without a record
    params: %i[order reason],
    serialize: ->(r) { r.slice(:id, :status) },
    errors: { already_shipped: "The order has shipped" },
    returns: Dex::Operation._Hash(String, Dex::Operation._Any)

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

A named kiosk requires an external name for each item. Dex checks the declarations when the class loads. This example assumes `Order::Cancel` has a permission check that can run before the caller provides an order ID.

## Item options

| Option | Applies to | Semantics |
|---|---|---|
| `as:` | both | Required external name on a named kiosk |
| `visible:` | both | **Required.** See [below](#visibility) |
| `params:` | both | Required list of allowed arguments or `:all`. Context mappings stay private. |
| `serialize:` | both | Required lambda or `:value`. For queries the lambda receives one record at a time. |
| `errors:` | operation | Required [public errors](#error-projection) |
| `returns:` | both | Optional Literal type. Dex validates the serialized value or each query record and derives the manifest schema from that type. |
| `annotations:` | both | Metadata for this item. Operation annotations stay separate. |
| `scope:`, `subject:`, `to:` | query | Supply a lambda or `scope: :authorized` with a subject. The bridge receives `purpose: :query` and defaults to `to: :index`. It must support any `scope_name:`, `scope_type:`, `with:` or `namespace:` options you use. |
| `total: false` | query | Skip the count. Otherwise a failed count fails the call. |
| `limit:`, `max_offset:`, `only_sorts:` | query | Restrict page size, offset and sort names |
| `unscoped_refs: :allow` | operation | Explicitly allow a `_Ref` without an authorization scope |

### Query scopes

The scope provider must return an Active Record relation or Mongoid criteria. Returning `nil`, `false` or an unrelated value gives `dispatch_failed`. Use `Order.none` for a successful search with no accessible records.

Dex intersects the authorized scope with the filtered and sorted query. Both `records` and `total` come from that restricted result.

### Visibility

Every item needs a visibility rule. Dex checks it when listing the item and again before dispatch.

- `true` lists the item for everyone. Operation permissions still apply.

- A lambda receives the principal and must return `true` or `false`.

- `:authorized` uses operation checks that can run without a record, such as `authorize subject: Order, to: :index`. Dex rejects this option on queries and operations with only record checks.

- `{ subject: Order, to: :index }` requests an explicit policy check through the bridge.

Both policy forms require a configured bridge that supports the options. If the check raises or returns a non-boolean, Dex omits the item from the manifest and returns `unknown_item` on dispatch. [Instrumentation](/tooling/instrumentation) reports the failure.

### Error projection

Choose the codes, messages and details a caller can see. By default runtime messages and details stay internal.

```ruby
operation Order::Place, as: "place_order",
  visible: :authorized, params: %i[product quantity], serialize: :value,
  errors: {
    already_shipped: "The order has shipped",
    payment_failed: { message: "Payment could not be completed",
                      details: ->(d) { d.slice(:decline_code) } }
  }
```

`errors: :all` requires a single static message for every code in [`contract.error_definitions`](/operation/errors), including codes from `rescue_from`. Dex rejects an ambiguous or missing message at declaration.

The kiosk reserves `unknown_item`, `invalid_params`, `not_authorized` and `dispatch_failed`. An operation may use these names internally, but you cannot declare them as public kiosk errors.

## Results

`Kiosk.call` returns `Ok` or `Err`. It converts `Dex::NotAuthorized` into a public error.

| Condition | Result |
|---|---|
| Unknown name, hidden item or failed visibility check | `Err(:unknown_item)` |
| Unknown or missing argument, invalid value, sort, limit or offset | `Err(:invalid_params)` with the path and expected type |
| Denial (any phase) | `Err(:not_authorized)` |
| Projected business error | `Err(code)` with the projected message/details |
| Undeclared public code, invalid serialized output or interceptor failure | `Err(:dispatch_failed)` |
| Success | `Ok(projected value)` |

## Dispatch order

```ruby
AgentKiosk.manifest              # visible items only – actor-specific, never cached
AgentKiosk.call(name, params:)   # Dex::Ok or Dex::Err
AgentKiosk.items                 # unfiltered developer introspection
```

1. Find the item by its external name and check its visibility.

2. Check the operation's authorization configuration and prepare arguments with [`Dex::Input`](/tooling/input). Record IDs are still IDs at this point.

3. Run interceptors. When an interceptor continues, Dex resolves references, builds the operation and checks permission before running guards.

4. Serialize the result, check it with [`Wire::Strict`](/tooling/wire-strict) and validate `returns:`. Query results include `records`, `total`, `limit` and `offset`. For errors, return only the public fields.

## `around_dispatch`

Use `around_dispatch` to rate-limit or audit a call after checking its arguments and before loading the records.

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

`dispatch` contains the external name, prepared arguments, reduced actor identity, item annotations and source class. Its data is frozen. Interceptors inherited from a parent wrap the child's interceptors.

Call the continuation at most once, on the same thread and fiber, before the interceptor returns. To stop early, return `Ok` or `Err`. Dex still validates successful output and uses the static message from the kiosk's `error` declaration. A raised exception or another return type gives `dispatch_failed`.

## Instrumentation

Subscribe to [`:kiosk_dispatch_started` and `:kiosk_dispatch_finished`](/tooling/instrumentation) to follow a call by dispatch ID. `:kiosk_dispatch_failed` reports internal failures. Notifications omit arguments, serialized results and the live principal.

## Inheritance

Subclasses inherit items, interceptors and error declarations. Override an item by external name or remove it with `remove "cancel_order"`. Removing an unknown item raises.

## The explain item

`explain true` adds a reserved item named `"explain"`. It checks visibility and resolves references the same way as a call. Dex reports guards only after permission checks pass. Invalid arguments, an unresolved reference and a denied operation all give this response.

```ruby
{ "item" => "cancel_order", "kind" => "operation",
  "authorized" => false, "callable" => false,
  "executable" => false, "guards" => [] }
```

For a query, `executable` means the input is valid and an authorized scope is available. Dex builds the query without fetching the result set.

## Using a kiosk in an application

The application can use the same declarations for several interfaces.

| Recipe | Built on |
|---|---|
| MCP server adapter | `manifest` → `tools/list`, `call` → `tools/call` |
| Generic API endpoint | `POST /ops/:name` → `Dex.with_actor(api_key) { Kiosk.call(...) }` → `Wire.encode` |
| CLI dispatcher | The same loop under `Dex.with_actor(Dex.system("cli"))` |
| Human approval | `around_dispatch` on destructive-annotated items → your own approval store |
| Per-actor rate limiting | `around_dispatch` + a counter store + a declared kiosk `error` |
| Agent audit trail | Recording recipe + `:operation_denied` / `:kiosk_dispatch_*` subscriptions |
