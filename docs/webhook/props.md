---
description: "Dex::Webhook typed extraction – prop with at: paths into the foreign payload, strict coercion, value-blind failures, and the _Ref ban."
---

# Typed Extraction

`prop` is dexkit's one word for typed input. On webhooks it gains one keyword – `at:`, a path into the parsed payload. Every declaration is simultaneously extraction, type validation (Literal), and documentation of exactly which slice of the provider's document your app depends on.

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

Inside `perform`, props are typed reader methods – `charge_id` is guaranteed to be a `String`, `amount` an `Integer`, before your code runs. The same Literal type cheatsheet as [Operation](/operation/properties) applies: `_Array(String)`, `_Union("succeeded", "failed")`, `_Nilable(Integer)`, and the rest. `desc:` is supported and flows into [export](/webhook/contracts).

## Paths

`at:` defaults to the prop name as a top-level key:

```ruby
prop :delivery_id_hint, String      # payload["delivery_id_hint"]
```

**String form** – dot-separated segments. Integer-looking segments index arrays:

```ruby
prop :charge_id, String, at: "data.object.id"
prop :first_line, String, at: "data.lines.0.id"   # arrays by index
```

Addressing is strict: String segments only enter Hashes, Integer segments only index Arrays. A String segment meeting an Array (or vice versa) is a missing path, not a silent nil.

**Array form** – the precise escape hatch. String and Symbol segments are hash keys, Integer segments are array indexes, so keys containing dots and *numeric hash keys* are expressible unambiguously:

```ruby
prop :line_id, String, at: ["data", "lines", 0, "id"]
prop :rate, Float, at: ["tiers", 0, "usage.metered"]   # a key with a dot
prop :first, String, at: ["positions", "0", "sku"]     # a "0" hash key
```

There are no wildcards and no JSONPath. When you need every element of an array, extract the array and iterate in `perform`:

```ruby
prop :lines, _Array(Hash), at: "data.lines"
```

**Subtree grabs** – declare a `Hash` prop to take a whole branch:

```ruby
prop :charge, Hash, at: "data.object"
```

## Coercion

String values parse through the shared scalar boundary table – the same mechanism `call_serialized` uses everywhere else in the library. `"4999"` satisfies an `Integer` prop, `"0.5"` a `Float`, an ISO 8601 string a `Time`. That's what makes `parses :form` bodies (all Strings on the wire) work with typed props without a webhook-specific interpretation of `prop`.

`coerce:` replaces the built-in string parsing for one prop – anything responding to `call`:

```ruby
prop :created, Time, at: "created", coerce: ->(v) { Time.at(v) }
```

Coercion has strict boundary semantics: a coercion failure is `:malformed`, never a silent nil.

## Failures are value-blind

A missing required path, a type mismatch, or a failed coercion classifies the delivery as `:malformed` (422 – redelivery cannot fix a schema mismatch). The failure is raised as `Dex::InvalidInput` carrying the class, the prop, the path, and the expected type – **never the offending value**.

```text
Stripe::ChargeSucceeded prop :amount at data.object.amount:
expected Integer, path missing or value did not match.
```

Value-blindness is a boundary guarantee, not a style choice: webhook payloads are foreign documents that can carry emails, card fragments, and tokens. A report that names the path but not the value is safe to log, relay to error trackers, and page on without leaking PII.

`prop?` paths that are absent or null resolve to nil – optional means optional.

## The `_Ref` ban

`_Ref` is rejected on webhook props at declaration time:

```ruby
prop :order, _Ref(Order), at: "data.object.metadata.order_id"
# => ArgumentError: Property :order uses _Ref, which is rejected on
#    webhook props. Webhook payloads carry the provider's identifiers.
#    Declare the external id as a String/Integer and resolve it inside
#    an authorized operation.
```

The rationale is security, not aesthetics. `_Ref` auto-fetches records from input – exactly right for internal boundaries where the caller is trusted. A webhook payload is untrusted input from the network: auto-fetching from it would let a forged or misrouted payload choose a database read. External IDs stay `String`/`Integer`; an authorized operation resolves them (`Order.find_by(stripe_charge_id:)`), where scoping decisions belong.

## Inheritance and overrides

Paths and coercions are inherited and overridable per prop – a subclass can redeclare a prop with a different `at:` when a provider version moves a field:

```ruby
class Stripe::ChargeSucceededV2 < Stripe::ChargeSucceeded
  on "charge.succeeded.v2"

  prop :charge_id, String, at: "object.id"   # moved in the new shape
end
```

Note that `on` itself is not inherited – the subclass answers only for its own declared values.

## Reserved names

These names collide with the webhook instance surface and are rejected at declaration:

`payload`, `metadata`, `call`, `call!`, `perform`, `meta`, `initialize`, `props_to_h`, `after_commit`, `principal`, `actor`

## The escape hatch

Props are the API; `payload` and `metadata` are the escape hatch inside `perform`:

```ruby
def perform
  payload                  # the full parsed document, deep-frozen
  metadata.delivery_id     # provider delivery id (nil when dedup false)
  metadata.execution_id    # wh_...
  metadata.received_at     # Time (UTC)
  metadata.headers         # only persist_headers-allowlisted values
end
```

Raw request headers are deliberately not part of `perform`'s surface – headers are a boundary concern (verify, route, dedup), and header sets carry secrets that must never ride a queue. A header a handler genuinely needs is allowlisted explicitly on the base class:

```ruby
persist_headers "X-GitHub-Delivery"
```

The allowlisted set is identical in `:inline` and `:async` mode – mode must not change the API a class is written against.

## What's next

- [Dispositions](/webhook/dispositions) – declaring each delivery's fate in `perform`
- [Verification](/webhook/verification) – parsing rules and the request contract
- [Contracts & Export](/webhook/contracts) – props with their paths in `to_h` and JSON Schema
- [Overview](/webhook/) – the full picture
