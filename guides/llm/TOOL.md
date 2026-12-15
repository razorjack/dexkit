# Dex::Kiosk and Dex::Tool

A [kiosk](https://dex.razorjack.net/tooling/kiosk) defines the operations and queries available to a caller. Use `manifest` for discovery and `call` for execution. `Dex::Tool` adapts that interface to RubyLLM. Add `gem "ruby_llm"` if you use the adapter.

Replace registry-wide tool lists with `Dex::Tool.for(YourKiosk)`. Add `explain true` to that kiosk to offer permission and guard checks.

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
# => Dex::Ok or Dex::Err

Dex.with_actor(current_user) do
  chat = RubyLLM.chat.with_tools(*Dex::Tool.for(AgentKiosk))
  chat.ask("Place an order for product 7, quantity 2")
end
```

---

## Dispatch results

`Kiosk.call(name, params: {})` returns `Dex::Ok` for success or `Dex::Err` for a public business error or one of four reserved codes.

| Code | Meaning |
|---|---|
| `:unknown_item` | The item is missing, hidden or its visibility check failed. |
| `:invalid_params` | A key, value, sort or page option is invalid. The diagnostic can include the path. |
| `:not_authorized` | Permission was denied or a scoped reference could not be resolved. |
| `:dispatch_failed` | An exception, unmapped error, invalid serializer output or interceptor failure occurred. Check instrumentation for the cause. |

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
  unscoped_refs: nil                # :allow permits unscoped references
```

Declare `visible:`, `params:`, `serialize:` and `errors:`. An operation needs `authorize` checks or `authorize false`. An undeclared operation can still run directly, but a kiosk rejects it at declaration.

Use `as:` to set the external name on a named kiosk. `Tool.from` can derive it from the class name.

### Visibility

- `true` lists the item for everyone. The operation still checks authorization on execution.
- `->(principal) { ... }` – lambda over the current principal (may be nil). Must return exactly true/false.
- `:authorized` – visible when the operation's *targetless* (class-level) authorize declarations pass for the current principal. Requires such a declaration; record-level checks can't run before params exist. Operations only.
- `{ subject: SomeClass, to: :action }` – an explicit class-level bridge check.

Both policy forms require a configured bridge with support for any `with:` and `namespace:` options. When a check raises or returns a non-boolean, Dex omits the item from the listing, returns `:unknown_item` on dispatch and reports the failure through instrumentation.

### Arguments and responses

Set `params:` to the allowed props or `:all`. Include every required external prop. Context mappings stay private. Use `_Ref(Model, scope: :authorized)` to resolve IDs in the principal's scope. An unscoped reference requires `unscoped_refs: :allow`.

`serialize:` accepts a lambda or `:value`. Convert models, times and decimals explicitly. `Dex::Wire::Strict` checks the result before Dex returns it.

Choose public error messages and details with `errors:`. Dex omits runtime messages by default.

```ruby
public_errors = {
  out_of_stock: "Product is out of stock",
  payment_failed: {
    message: "Payment failed",
    details: ->(d) { d.slice(:decline_code) }
  }
}
```

Pass `errors: public_errors` to the item declaration. Use `errors: :all` only if every code has one unambiguous static message.

A code without a public mapping becomes `:dispatch_failed`. Dex checks the result of a `details:` lambda with `Wire::Strict`.

Use `returns:` to validate the serialized value, for example `Dex::Operation._Hash(String, String)`. A mismatch gives `:dispatch_failed`. Item `annotations:` appear in the manifest and interceptor data. Operation annotations don't carry over.

### Operation dispatch order

Dex checks visibility and authorization settings, prepares input, runs interceptors, resolves references and checks permission. It then runs the operation and validates the serialized result.

- `Dex::NotAuthorized` and scoped-ref misses → `Err(:not_authorized)`.
- `Dex::InvalidInput` becomes `Err(:invalid_params)` with the offending path.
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
  returns: Dex::Operation._Hash(String, Dex::Operation._Any),  # optional per-record output type
  annotations: nil,
  scope_name: nil, scope_type: nil, # bridge scope options (capability-validated)
  with: nil, namespace: nil         # explicit policy / lookup namespace
```

Declare the query's base scope and supply a kiosk scope. Use `scope: :authorized` with `subject:` for a policy scope, or pass a lambda with zero arguments or the current principal as its argument. Return a relation or criteria. `Model.none` gives an empty result. A missing or invalid scope gives `:dispatch_failed`.

Dex intersects the final relation with the supplied scope after filtering and sorting. Both `records` and `total` use this result. A failed count gives `:dispatch_failed` unless you skip the count with `total: false`.

The kiosk uses `Query.from_serialized`. Exclude references and context mappings from `params:`. Clients can supply `sort`, `limit` and `offset`. `only_sorts:` restricts the available sorts. `limit:` sets the default and maximum page size. Invalid parameters, including offsets above `max_offset:`, give `:invalid_params`.

### Query result

```ruby
result.value
# => { "records" => [{ "id" => 42, "status" => "pending" }],
#      "total" => 1, "limit" => 25, "offset" => 0 }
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

Use an interceptor for work that needs the prepared arguments before Dex loads records, such as rate limiting.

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
| `params` | Frozen arguments with record IDs |
| `actor_identity` | reduced identity `{ type:, id: }` or nil |
| `annotations` | the item's annotations |

Call `execute.call` at most once in the same thread and fiber, before the interceptor returns. Parent interceptors wrap child interceptors.

To stop early, return `Dex::Ok` with a valid serialized value or `Dex::Err` with a kiosk-declared code. Dex uses the declared public message and checks the output type. Other return types and exceptions give `:dispatch_failed`.

---

## The Explain Item

`explain true` exposes a preflight item. The LLM calls `explain` with `{ "name" => "place_order", "params" => { ... } }`:

```ruby
# Operation target:
{ "item" => "place_order", "kind" => "operation",
  "authorized" => true, "callable" => true, "executable" => true,
  "guards" => [{ "name" => "out_of_stock", "passed" => true }] }

# Query target:
{ "item" => "search_orders", "kind" => "query", "executable" => true }
```

For operations, `authorized` reports permission, `callable` reports guards and `executable` requires both. Invalid arguments, a missing scoped reference or a denial set all three to false and leave `guards` empty.

For queries, `executable` requires valid arguments and an authorized scope. Dex builds the query without fetching the matching rows. Missing or hidden items and attempts to explain `explain` return `:unknown_item`.

---

## Manifest

`kiosk.manifest` builds the actor-specific listing: visible items only, never cached (visibility is a per-principal answer), everything passed through `Wire::Strict` (string keys throughout).

```ruby
manifest = AgentKiosk.manifest
manifest.fetch("items").map { |item| item.fetch("name") }
```

Param schemas are derived from the projection – only projected props appear, with `desc:` prop descriptions.

---

## Dex::Tool

### Tool.for(kiosk)

```ruby
tools = Dex.with_actor(user) { Dex::Tool.for(AgentKiosk) }
chat = RubyLLM.chat.with_tools(*tools)
```

`Tool.for` returns a RubyLLM tool for each visible item, including `explain` when enabled.

Each tool provides these methods.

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

## Identity and concurrency

Build the list inside `Dex.with_actor`. Rebuild it when the principal changes. Each tool checks visibility and permissions again using the identity present at execution.

Install identity in each thread or fiber used by concurrent executors. Without it, visibility rules and policies receive `nil`. Your application decides which anonymous calls are allowed.

```ruby
# A pooled executor thread has no identity – install it per execution:
Thread.new do
  Dex.with_actor(user) { tool.execute(**params) }
end
```

`Dex.with_context(...)` still supplies ambient values for context-mapped props; those props are never part of any kiosk projection, so the LLM neither sees nor supplies them.

---

## Instrumentation

Subscribe to `:kiosk_dispatch_started` and `:kiosk_dispatch_finished` to follow each dispatch by ID. `:kiosk_dispatch_failed` includes the error class. Notifications omit arguments and serialized output and include only the actor's type and ID.
