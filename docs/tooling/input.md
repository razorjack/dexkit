---
description: "Dex::Input checks allowed keys and values before dispatch. Validate pagination and locate invalid arguments with Dex::InvalidInput."
---

# Input Preparation

Use `Dex::Input.prepare` when a caller sends a hash and your application accepts only certain fields. The returned hash uses symbol keys.

```ruby
Dex::Input.prepare(Order::Place, params, projection: %i[product quantity])
# => { product: 7, quantity: 2 }
```

## prepare

Pass a class or string as `source` to identify the caller in diagnostics. Set `projection:` to the allowed key names as an array of symbols.

Dex accepts string and symbol keys and rejects duplicates after conversion, unknown keys and other key types. It leaves absent keys out so the constructor can apply defaults and context.

With `values: :strict`, the default, [`Dex::Wire::Strict`](/tooling/wire-strict) checks each value and converts symbols to strings. Use `values: :raw` to leave conversion to the next step. Neither mode looks up records by ID.

```ruby
Dex::Input.prepare(Order::Place, { "product" => 7, "quantit" => 2 },
  projection: %i[product quantity])
# => raises Dex::InvalidInput:
#    "Order::Place received unknown key \"quantit\".
#     Allowed keys: :product, :quantity."
```

## Dex::InvalidInput

Invalid keys, values and pagination options raise `Dex::InvalidInput`. It inherits from `ArgumentError` and has two readers.

- `path` – JSONPath-style location of the problem (`"$.quantity"`, `"$.reason.note"`)
- `expected` – the expected type, when one exists

Diagnostics name the path and expected type. They omit the rejected value. Paths can include names supplied by the caller.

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

`Dex::Input.pagination` checks the supplied page size and offset against configured bounds and returns `{ limit:, offset: }`.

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

An invalid integer, nonpositive limit or value outside the bounds raises `Dex::InvalidInput` with `path` and `expected`.

```ruby
Dex::Input.pagination(limit: 51, default_limit: 50)
# => raises Dex::InvalidInput: "limit must be between 1 and 50."
#    path: "$.limit", expected: "Integer in 1..50"
```

## Where it runs

[`call_serialized`](/operation/calling-convention#call_serialized) uses `values: :raw` before converting props. [`Query.from_serialized`](/query/from-serialized) and [kiosk dispatch](/tooling/kiosk) use strict input checks.
