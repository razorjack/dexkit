---
description: "Dex::Wire encodes operation results and exceptions as hashes for storage or transport. Decode them to recover a result or raise a failure."
---

# Wire Format

When storing a job's outcome or replying to another service, use `Dex::Wire.execute` to encode a result or capture an exception. If you already have `Ok` or `Err`, use `encode` directly.

## Encoding

```ruby
# Capture a block's outcome – including uncaught exceptions.
hash = Dex::Wire.execute(operation: "Order::Place", service: "orders") do
  Order::Place.call(customer: 42, product: 7, quantity: 2)
end

# Direct encode of a known Ok/Err.
Dex::Wire.encode(result)
```

The returned hash identifies the outcome by status.

```ruby
# Success
{ status: "ok", value: "ord_123" }

# Business error
{ status: "error", code: "out_of_stock", message: "SKU-123 is out",
  details: { sku: "SKU-123" } }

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

Include `Dex::Match` to match results with `Ok` and `Err`.

```ruby
result = Dex::Wire.decode(hash)
# => Dex::Ok | Dex::Err

case result
in Ok[value]  then puts "ok: #{value}"
in Err[error] then puts "err: #{error.code} – #{error.message}"
end
```

The following statuses raise when decoded.

| Wire hash | Raises |
|---|---|
| `status: "failed"` | `Dex::Wire::FailedOutcome` – carries service, operation, exception_class, exception_message, trace_id |
| `status: "denied"` | `Dex::NotAuthorized` – reconstructed with operation, action, actor, target |
| `status: "not_found"` | `Dex::Wire::NotFound` – carries key |
| unrecognized shape | `Dex::Wire::MalformedResponse` |

`decode` accepts both string and symbol keys, including hashes parsed from JSON.

## Denied

`execute` gives [permission denials](/operation/authorization) their own status.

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

The hash omits absent fields and contains only descriptors for the actor and target. Decoding it raises `Dex::NotAuthorized`. A [kiosk](/tooling/kiosk) converts denial to `Err(:not_authorized)` before encoding, so a kiosk response has `status: "error", code: "not_authorized"`.

## Not found

Use `not_found` when a routing lookup fails.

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
in Ok[value] then process(value)
in Err[error] then queue_retry(error)
end
```

Store the encoded hash in a JSON column and decode it when you need the original outcome.

## Strict projection

Wire encoding may convert objects to strings or hashes. To reject unsupported values before returning data to a caller, use [`Dex::Wire::Strict`](/tooling/wire-strict).
