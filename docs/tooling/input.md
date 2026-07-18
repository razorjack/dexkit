---
description: "Dex::Input – strict input preparation for external boundaries: key normalization, unknown-key rejection, value-blind failures, pagination bounds."
---

# Input Preparation

`Dex::Input` defends a boundary before anything executes. Where keyword arguments trust the caller, `Dex::Input.prepare` takes an untrusted hash and returns a symbol-keyed hash of exactly the keys you projected – or raises `Dex::InvalidInput` telling the caller what's wrong without ever echoing their value.

```ruby
Dex::Input.prepare(Order::Place, params, projection: %i[product quantity])
# => { product: 7, quantity: 2 }
```

## prepare

`prepare(source, hash, projection:, values: :strict)` enforces, in order:

- **Hash in, symbol-keyed hash out** – String and Symbol keys are both accepted and normalized; any other key class raises.
- **Duplicate detection** – the same key arriving as both a String and a Symbol raises. Neither may silently win.
- **Unknown-key rejection** – `projection:` is the allowlist (an Array of Symbols). Anything outside it raises, naming the allowed keys.
- **Missing keys stay missing** – no `nil` filling, so downstream defaults and ambient context injection still apply.
- **Value normalization** – with `values: :strict` (the default), every value passes through [`Dex::Wire::Strict`](/tooling/wire-strict): JSON-primitive data only, Symbols normalized to Strings. `values: :raw` passes values untouched, for boundaries that coerce afterwards.

`source` labels the error messages – pass the class guarding the boundary, or a String.

No coercion happens and nothing executes: record IDs stay IDs, nothing is loaded. `prepare` shapes input; what the input *means* is the next layer's job.

```ruby
Dex::Input.prepare(Order::Place, { "product" => 7, "quantit" => 2 },
  projection: %i[product quantity])
# => raises Dex::InvalidInput:
#    "Order::Place received unknown key \"quantit\".
#     Allowed keys: :product, :quantity."
```

## Dex::InvalidInput

One typed failure for every strict input problem: unknown keys, duplicate keys, wrong key types, unsafe values, pagination violations. It subclasses `ArgumentError` – at an in-process call site, invalid input is argument misuse – and carries two readers:

- `path` – JSONPath-style location of the problem (`"$.quantity"`, `"$.reason.note"`)
- `expected` – the expected type, when one exists

The error is value-blind by contract: it names the path and the expectation, never the offending value, so messages are safe to relay to external callers.

```ruby
begin
  Dex::Input.prepare(Order::Place, { "quantity" => 2, :quantity => 3 },
    projection: %i[quantity])
rescue Dex::InvalidInput => e
  e.path  # => "$.quantity"
  # "Order::Place received \"quantity\" as both a String and a
  #  Symbol key. Remove one of the colliding keys."
end
```

## pagination

`Dex::Input.pagination` validates external `limit`/`offset` values against declared bounds and returns `{ limit:, offset: }`:

```ruby
Dex::Input.pagination(default_limit: 25)
# => { limit: 25, offset: 0 }

Dex::Input.pagination(limit: "50", offset: 100,
  default_limit: 25, max_limit: 100)
# => { limit: 50, offset: 100 }
```

| Keyword | Meaning |
|---|---|
| `default_limit:` | Page size when `limit:` is absent; also the maximum unless `max_limit:` raises it |
| `limit:` | External value – Integer or integer String, must be in `1..max_limit` |
| `offset:` | External value – Integer or integer String, must be in `0..max_offset`; defaults to `0` |
| `max_limit:` | Raises the limit ceiling above `default_limit` |
| `max_offset:` | Offset ceiling, default `10_000` |

Non-integers, zero or negative limits, and out-of-bounds values all raise `Dex::InvalidInput` with `path` and `expected` set:

```ruby
Dex::Input.pagination(limit: 51, default_limit: 50)
# => raises Dex::InvalidInput: "limit must be between 1 and 50."
#    path: "$.limit", expected: "Integer in 1..50"
```

## Where it runs

Every strict boundary in dexkit is built on `Dex::Input`: [`call_serialized`](/operation/calling-convention#call_serialized) (with `values: :raw` – prop types coerce afterwards), [`Query.from_serialized`](/query/from-serialized), and [kiosk](/tooling/kiosk) dispatch. Use it directly when rolling your own – a webhook endpoint, a queue consumer, an internal RPC edge.
