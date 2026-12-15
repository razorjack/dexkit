---
description: "Dex::Id generates prefixed IDs with a timestamp and random suffix. Parse IDs and build deterministic keys from named values."
---

# Stripe-Style IDs

Use a prefix to identify the kind of record in logs, URLs and support requests. The rest of the ID encodes a timestamp and a random suffix.

```ruby
Dex::Id.generate("ord_")
# => "ord_2GvZx8KpaBcDeFgHjKmN"
```

dexkit uses `Dex::Id` internally for operation IDs (`op_`), func IDs (`fn_`), event IDs (`ev_`), trace IDs (`tr_`), handler execution IDs (`hd_`), kiosk dispatch IDs (`dsp_`), webhook execution IDs (`wh_`), and webhook claim tokens (`whc_`). The generator is a general-purpose utility available for your own models and domain objects.

## Generate

```ruby
Dex::Id.generate("ord_")
# => "ord_2GvZx8KpaBcDeFgHjKmN"
#     |   |          |
#     |   |          └── 12 chars random (base58)
#     |   └── 8 chars timestamp (base58-encoded milliseconds)
#     └── prefix
```

Start the prefix with a lowercase ASCII letter and end it with an underscore. Between them you can use lowercase ASCII letters, digits and underscores.

```ruby
Dex::Id.generate("ord_")              # ok
Dex::Id.generate("order_item_")       # ok – internal underscores are fine
Dex::Id.generate("v2_order_")         # ok

Dex::Id.generate("Op_")              # ArgumentError – uppercase not allowed
Dex::Id.generate("ord")              # ArgumentError – must end with _
```

### Random width

The `random:` option controls the width of the random suffix. Default is 12, minimum is 8.

```ruby
Dex::Id.generate("ord_")              # 8 timestamp + 12 random = 20-char payload
Dex::Id.generate("ord_", random: 8)   # 8 timestamp + 8 random  = 16-char payload
Dex::Id.generate("ord_", random: 16)  # 8 timestamp + 16 random = 24-char payload
```

Choose the width based on how many IDs with the same prefix you generate in a millisecond. See [Collision resistance](#collision-resistance).

## Scope keys

Use `Dex::Id.scope_key` to build a repeatable key from a namespace and named values, for example to identify a repeated payment request.

```ruby
Dex::Id.scope_key("Order::Place", customer_id: 42, product_id: 7)
# => "Order::Place/customer_id=42/product_id=7"

Dex::Id.scope_key("charge", order_id: 99)
# => "charge/order_id=99"
```

Dex sorts the component names alphabetically and URL-encodes their values. Argument order doesn't affect the result.

```ruby
Dex::Id.scope_key("import", source: "file/path", id: "a&b")
# => "import/id=a%26b/source=file%2Fpath"
```

The following inputs raise `ArgumentError`.

```ruby
Dex::Id.scope_key("", foo: 1)
# → ArgumentError: namespace must be a non-empty String

Dex::Id.scope_key("ns")
# → ArgumentError: at least one component is required
```

## Parse

Use `parse` to recover the prefix, timestamp and suffix.

```ruby
parsed = Dex::Id.parse("ord_2GvZx8KpaBcDeFgHjKmN")
parsed.prefix     # => "ord_"
parsed.created_at # => 2026-03-13 14:22:33.421 UTC
parsed.random     # => "aBcDeFgHjKmN"
```

`parse` returns a `Dex::Id::Parsed` value object (a `Data.define`) with three fields: `prefix`, `created_at` (UTC `Time`), and `random`.

Parsing works for any prefix format – it finds the last `_` in the string and uses that as the prefix boundary (`_` is not in the base58 alphabet).

Invalid input raises `ArgumentError`.

```ruby
Dex::Id.parse("abc123")         # no underscore – can't determine prefix
Dex::Id.parse("ord_12345678")   # payload too short
Dex::Id.parse("ord_0000000000") # '0' is not a base58 character
```

## Properties

The Base58 alphabet omits `0`, `O`, `I` and `l`. The eight timestamp characters encode milliseconds from the system clock. With bytewise comparison, IDs that share a prefix sort approximately by creation time. The random suffix determines the order within a millisecond. Clock changes and differences between hosts also affect ordering.

## Collision resistance

Two generated IDs can match only if the prefix, timestamp and suffix all match. With a 12-character suffix, there are `58**12` possible suffixes per prefix and millisecond.

For `n` IDs in the same millisecond, the expected number of matching pairs is `n * (n - 1) / (2 * 58**width)`, assuming independent, uniformly random characters. For 1,000 IDs, that is about `3.9 × 10⁻⁹` matching pairs at width 8 and `3.4 × 10⁻¹⁶` at width 12. Use a unique index if duplicates must be rejected.

## Recipes

### ActiveRecord – string primary key

```ruby
class Order < ApplicationRecord
  before_create { self.id ||= Dex::Id.generate("ord_") }
end
```

Use a string primary key in the migration.

```ruby
create_table :orders, id: :string do |t|
  # ...
end
```

### Mongoid

```ruby
class Order
  include Mongoid::Document

  field :_id, type: String, default: -> { Dex::Id.generate("ord_") }
end
```

### External reference (not a primary key)

```ruby
class Shipment < ApplicationRecord
  before_create { self.tracking_id ||= Dex::Id.generate("shp_") }
end
```

### Debugging

```ruby
Dex::Id.parse(order.id).created_at
# => 2026-03-13 14:22:33.421 UTC
```

## Trade-offs

Anyone who has an ID can recover its creation timestamp. If you need a public identifier that omits that information, consider a prefix followed by `SecureRandom.uuid`.
