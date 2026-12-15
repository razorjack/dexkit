---
description: "Dex::Webhook reads typed fields from a provider payload. Use at: for nested data and coerce: for custom formats."
---

# Typed extraction

Declare each value that `perform` needs with `prop` or `prop?`. The `at:` option tells Dex where to look in the parsed payload. In this example `amount` is an Integer by the time `perform` runs.

```ruby
class Stripe::ChargeSucceeded < StripeWebhook
  on "charge.succeeded"

  prop :charge_id, String, at: "data.object.id"
  prop :amount, Integer, at: "data.object.amount"
  prop? :receipt_email, String, at: "data.object.receipt_email"

  def perform
    order = Order.find_by(stripe_charge_id: charge_id)
    Order::MarkPaid.new(order: order).call!
  end
end
```

## Paths

Omit `at:` for a top-level key with the same name as the prop.

```ruby
prop :delivery_id_hint, String      # payload["delivery_id_hint"]
```

In a dotted path, numeric segments select array elements.

```ruby
prop :charge_id, String, at: "data.object.id"
prop :first_line, String, at: "data.lines.0.id"   # arrays by index
```

Use an array path for keys that contain dots or look like numbers. Strings and Symbols select hash keys. Integers select array positions. A segment that doesn't match its container counts as a missing path.

```ruby
prop :line_id, String, at: ["data", "lines", 0, "id"]
prop :rate, Float, at: ["tiers", 0, "usage.metered"]   # a key with a dot
prop :first, String, at: ["positions", "0", "sku"]     # a "0" hash key
```

To read every item, extract the array and iterate over it in `perform`. Paths don't support wildcards.

```ruby
prop :lines, _Array(Hash), at: "data.lines"
```

A Hash prop can also hold a whole object.

```ruby
prop :charge, Hash, at: "data.object"
```

## Coercion

Dex uses the same string conversions as [`call_serialized`](/operation/calling-convention#call_serialized). For example, `"4999"` becomes an Integer and an ISO 8601 timestamp can become a Time. A callable `coerce:` replaces the string conversion for that prop.

```ruby
prop :created, Time, at: "created", coerce: ->(v) { Time.at(v) }
```

An absent or null optional field becomes `nil`. Missing required fields, conversion failures and type mismatches produce `:malformed` (422). `Dex::InvalidInput` identifies the prop, path and expected type and omits the submitted value.

```text
Stripe::ChargeSucceeded prop :amount at data.object.amount:
expected Integer, path missing or value did not match.
```

## Provider IDs

Declare external identifiers as strings or numbers. Dex rejects `_Ref` in webhook declarations because it would perform a model lookup while reading provider data. Resolve the ID in application code where you can choose the right account and [authorization policy](/operation/authorization).

## Inheritance

Subclasses inherit paths and conversions. Redeclare a prop if a new event version moves a field. Each handler must declare its own `on`.

```ruby
class Stripe::ChargeSucceededV2 < Stripe::ChargeSucceeded
  on "charge.succeeded.v2"

  prop :charge_id, String, at: "object.id"   # moved in the new shape
end
```

## Reserved names

`payload`, `metadata`, `call`, `call!`, `perform`, `meta`, `initialize`, `props_to_h`, `after_commit`, `principal` and `actor` are reserved.

## Payload and metadata

Use `payload` for the full parsed document and `metadata` for information about the delivery.

```ruby
def perform
  payload                  # the full parsed document, deep-frozen
  metadata.delivery_id     # provider delivery id (nil when dedup false)
  metadata.execution_id    # wh_...
  metadata.received_at     # Time (UTC)
  metadata.headers         # only persist_headers-allowlisted values
end
```

Request headers can contain credentials. To make a particular header available in `metadata.headers`, list it on the provider class. Inline handlers and background jobs receive the same selection.

```ruby
persist_headers "X-GitHub-Delivery"
```

[Contract exports](/webhook/contracts) include declared prop paths and descriptions.
