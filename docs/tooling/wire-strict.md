---
description: "Dex::Wire::Strict – the strict JSON projection for boundary output: Symbols normalize to Strings, everything non-primitive raises with a path."
---

# Wire Strict

`Dex::Wire::Strict` is a strict JSON projection. `call` takes a value and returns its normalized form – String keys throughout, Symbols converted to Strings – or raises `Dex::Wire::UnsafeValue` naming the exact path of the first thing that cannot safely cross a serialization boundary.

```ruby
Dex::Wire::Strict.call({ status: :ok, items: [{ id: 1 }] })
# => { "status" => "ok", "items" => [{ "id" => 1 }] }

Dex::Wire::Strict.call({ created_at: Time.now })
# => raises Dex::Wire::UnsafeValue:
#    "Time values are not allowed. Convert it to a String first
#     (e.g. value.iso8601) (at $.created_at)"
```

This is the projection every outgoing [kiosk](/tooling/kiosk) value passes through – serialized operation results, query records, projected error details, and the manifest itself. If a serialize lambda accidentally returns a model, the value never leaves the process.

## What passes

`nil`, `true`/`false`, `String`, `Integer`, finite `Float`, and `Hash`/`Array` nestings of the same. The one deliberate normalization is Symbols becoming Strings – keys and values alike. The input is never mutated; hashes and arrays come back as new objects.

## What raises

Everything else. Each rejection carries a prescriptive message and the path to the offending value:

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

The path is JSONPath-style, rooted at `$`:

```ruby
begin
  Dex::Wire::Strict.call({ line_items: [{ price: BigDecimal("9.99") }] })
rescue Dex::Wire::UnsafeValue => e
  e.path  # => "$.line_items[0].price"
end
```

## Strict vs Sanitizer

`Dex::Wire::Sanitizer` is the permissive twin: it coerces anything into a JSON-safe shape – objects go through `as_json` or `to_s`, exceptions become `"Class: message"`. That's the right behavior for telemetry, where a payload must never crash the pipeline. Strict is for data boundaries, where a coerced approximation is a leak waiting to happen – rejecting keeps the mistake inside the process.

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

Reach for it directly when building your own boundary – anywhere data leaves your process and "probably serializes fine" isn't good enough.
