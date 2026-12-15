---
description: "Dex::Wire::Strict checks JSON values, converts symbols to strings and reports the path of a value that needs explicit serialization."
---

# Wire Strict

Call `Dex::Wire::Strict.call` to check that a value contains only supported JSON data. A failure identifies the path of the invalid value.

```ruby
Dex::Wire::Strict.call({ status: :ok, items: [{ id: 1 }] })
# => { "status" => "ok", "items" => [{ "id" => 1 }] }

Dex::Wire::Strict.call({ created_at: Time.now })
# => raises Dex::Wire::UnsafeValue:
#    "Time values are not allowed. Convert it to a String first
#     (e.g. value.iso8601) (at $.created_at)"
```

A [kiosk](/tooling/kiosk) checks its manifest, serialized results, query records and public error details this way. A serializer that accidentally returns a model fails the check.

## What passes

Dex accepts `nil`, booleans, strings, integers, finite floats and nested hashes and arrays of those values. It converts symbols to strings in keys and values and returns new containers.

## What raises

Dex rejects other values. Convert them explicitly before returning them.

| Rejected | Fix |
|---|---|
| Models and arbitrary objects | Serialize to primitive data first – Strict never calls `as_json` for you |
| `Time` / `Date` / `DateTime` | Convert explicitly, e.g. `value.iso8601` |
| `BigDecimal` | `value.to_s` or `value.to_f` |
| `Float::NAN` / `Float::INFINITY` | Not JSON-safe – replace with `nil` or a finite number |
| Hash keys that aren't String or Symbol | Use String or Symbol keys |
| Duplicate keys after stringification | `{ "order" => 1, order: 2 }` – remove one; neither may silently win |
| Circular references | Acyclic data only (shared subtrees are fine) |
| Nesting deeper than `MAX_DEPTH` (64) | Flatten the structure |

A path starts at `$` and identifies the field or array entry that failed.

```ruby
begin
  Dex::Wire::Strict.call({ line_items: [{ price: BigDecimal("9.99") }] })
rescue Dex::Wire::UnsafeValue => e
  e.path  # => "$.line_items[0].price"
end
```

## Strict vs Sanitizer

`Dex::Wire::Sanitizer` can use `as_json` or `to_s` for unknown objects and converts exceptions to `"Class: message"`. These conversions can include private fields. Use `Strict` if the caller should receive only the fields your serializer explicitly returns.

| | `Wire::Sanitizer` | `Wire::Strict` |
|---|---|---|
| Unknown objects | coerced via `as_json` / `to_s` | raises |
| `Time` / `Date` / `BigDecimal` | coerced | raises, with a conversion hint |
| Duplicate String/Symbol keys | last one wins | raises |
| Cycles and depth | not guarded | raises |
| Built for | telemetry, instrumentation | kiosk output, manifests, strict input |

## Where it runs

- Every outgoing kiosk value: serialized results, query records, projected error details, interceptor outcomes, and the entire manifest.
- [`Dex::Input.prepare`](/tooling/input) with `values: :strict` – each incoming value is normalized through Strict, with failures rebased into `Dex::InvalidInput`.

A valid string can still contain sensitive information. Check which fields the serializer includes.
