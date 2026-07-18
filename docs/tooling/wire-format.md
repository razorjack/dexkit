---
description: "Dex::Wire – canonical codec for encoding Ok, Err, and uncaught-exception outcomes as JSON-safe hashes, and decoding them back."
---

# Wire Format

`Dex::Wire` is a canonical codec for operation outcomes. It turns `Dex::Ok`, `Dex::Err`, and uncaught exceptions into JSON-safe hashes, and decodes them back. Use it anywhere an outcome has to survive a process boundary – audit trails, async job results, replay-from-storage, cross-service replies.

## Encoding

```ruby
# Capture a block's outcome – including uncaught exceptions.
hash = Dex::Wire.execute(operation: "Order::Place", service: "orders") do
  Order::Place.call(customer: 42, product: 7, quantity: 2)
end

# Direct encode of a known Ok/Err.
Dex::Wire.encode(result)
```

The common outcome shapes:

```ruby
# Success
{ status: "ok", value: "ord_123" }

# Business error
{ status: "error", code: "out_of_stock", message: "SKU-123 is out", details: {...} }

# Uncaught exception
{
  status: "failed",
  service: "orders",
  operation: "Order::Place",
  exception_class: "ActiveRecord::ConnectionNotEstablished",
  exception_message: "connection refused",
  trace_id: "tr_abc"
}
```

`service:` defaults to nil – set it via `Dex.configuration.service_name` or pass it explicitly. The `trace_id` is pulled from the active `Dex::Trace` when an exception propagates through `execute`.

## Decoding

```ruby
result = Dex::Wire.decode(hash)
# => Dex::Ok | Dex::Err

case result
in Dex::Ok[value]  then puts "ok: #{value}"
in Dex::Err[error] then puts "err: #{error.code} – #{error.message}"
end
```

Decode raises for non-Ok/Err shapes:

| Wire hash | Raises |
|---|---|
| `status: "failed"` | `Dex::Wire::FailedOutcome` – carries service, operation, exception_class, exception_message, trace_id |
| `status: "denied"` | `Dex::NotAuthorized` – reconstructed with operation, action, actor, target |
| `status: "not_found"` | `Dex::Wire::NotFound` – carries key |
| unrecognized shape | `Dex::Wire::MalformedResponse` |

Both string-keyed and symbol-keyed hashes decode. Round-trip through JSON is safe.

## Denied

An [authorization](/operation/authorization) denial is a decision, not a crash. `execute` catches `Dex::NotAuthorized` before the generic failure capture and encodes it as its own canonical status:

```ruby
Dex::Wire.execute { Order::Cancel.call!(order: 42) }
# => {
#   status: "denied",
#   operation: "Order::Cancel",
#   action: "cancel",
#   actor: { type: "user", id: "7" },
#   target: { class: "Order", id: "42" },
#   trace_id: "tr_abc"
# }
```

Absent fields are omitted. The payload carries only safe reconstruction data – the reduced actor identity (`{ type:, id: }`) and a target descriptor, never the live principal or the record. Decoding a denied hash raises a reconstructed `Dex::NotAuthorized` with the same fields.

There is no `Dex::Denied` result class – denial never becomes a pattern-matchable result at this boundary. Note the contrast with [Dex::Kiosk](/tooling/kiosk): `Wire.execute` wraps a raw call, so a denial crosses the wire as `status: "denied"`; `Kiosk.call` scrubs denial into `Err(:not_authorized)` at its own boundary, so encoding a kiosk outcome yields a normal `{ status: "error", code: "not_authorized" }`.

## Not found

A sentinel for routing layers whose lookup key is unknown:

```ruby
Dex::Wire.not_found(key: "orders.unknown")
# => { status: "not_found", key: "orders.unknown" }
```

Decoding this raises `Dex::Wire::NotFound`, which keeps it distinct from a business error or a crash.

## A replay example

```ruby
row = AuditLog.find_by!(execution_id: "op_xyz")
outcome = Dex::Wire.decode(row.outcome_hash)

case outcome
in Dex::Ok[value] then process(value)
in Dex::Err[error] then queue_retry(error)
end
```

Store `Dex::Wire.execute { ... }` output in any JSON column; decode later when you need to branch on the outcome without re-running the operation.

## Strict projection

`Dex::Wire` coerces values into JSON-safe shapes – fine for telemetry and storage. When a boundary must *refuse* anything that isn't already primitive data (models, `Time`, `BigDecimal`, cycles), use [Dex::Wire::Strict](/tooling/wire-strict) instead.
