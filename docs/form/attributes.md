---
description: "Dex::Form casts fields with Active Model. Set required and optional fields, normalize values and supply defaults from context."
---

# Fields & Normalization

## Declaring fields

Declare required fields with `field` and optional fields with `field?`.

```ruby
class Employee::Form < Dex::Form
  field :name, :string
  field :email, :string, desc: "Work email"
  field :department, :string, default: "Engineering"
  field? :bio, :string
  field? :priority, :integer, default: 0
end
```

### `field` vs `field?`

| | `field` | `field?` |
|---|---|---|
| **Required by default** | Yes – blank values are invalid | No |
| **Default** | None (unless `default:` given) | `nil` (unless `default:` given) |
| **In JSON Schema** | Listed in `required` | Not required |
| **Mirrors** | `prop` in Operation/Event | `prop?` in Operation/Event |

### Options

| Option | Description |
|--------|-------------|
| `desc:` | Human-readable description (for introspection and JSON Schema export) |
| `default:` | Default value (passed through to ActiveModel) |

All other options are forwarded to ActiveModel's `attribute`.

### Available types

| Type | Ruby class | Casts from |
|------|-----------|------------|
| `:string` | `String` | anything via `.to_s` |
| `:integer` | `Integer` | `"42"` → `42` |
| `:float` | `Float` | `"3.14"` → `3.14` |
| `:decimal` | `BigDecimal` | `"9.99"` → `BigDecimal("9.99")` |
| `:boolean` | `TrueClass`/`FalseClass` | `"1"`, `"true"` → `true` |
| `:date` | `Date` | `"2024-01-15"` → `Date` |
| `:datetime` | `Time` | ISO 8601 strings |
| `:time` | `Time` | ISO 8601 strings |

Casting can turn a typo into a valid value. For example, an integer field can turn `"abc"` into `0`. If zero is a valid input and you need to reject nonnumeric text, validate the original string before converting it.

### Required fields

Dex checks required fields when you call `valid?`. An unconditional presence validator replaces the default check. Conditional validators leave it in place.

For `field :active, :boolean`, `false` is a valid answer. Only `nil` counts as missing.

If the requirement itself depends on a condition, start with `field?`.

```ruby
field? :published_at, :datetime
validates :published_at, presence: true, on: :publish
```

### Active Model attributes

Use `attribute` for a value you want to keep out of the field registry and class export.

```ruby
field :name, :string       # tracked, auto-presence, in export
attribute :temp, :string   # raw ActiveModel, not in field registry
```

## Normalization

On Rails 7.1 and later, `normalizes` applies during initialization, when you call `assign_attributes` and when you set a field directly.

```ruby
class Employee::Form < Dex::Form
  field :email, :string
  field :phone, :string

  normalizes :email, with: ->(value) { value&.strip&.downcase.presence }
  normalizes :phone, with: ->(value) { value&.gsub(/\D/, "").presence }
end

form = Employee::Form.new(
  email: "  ALICE@EXAMPLE.COM  ",
  phone: "(555) 123-4567"
)
form.email  # => "alice@example.com"
form.phone  # => "5551234567"

form.email = "  BOB@TEST.COM  "
form.email  # => "bob@test.com"
```

### Multiple attributes

One normalizer can apply to several fields.

```ruby
normalizes :first_name, :last_name, with: ->(value) { value&.strip.presence }
```

### Nil handling

Returning `nil` clears the field. For example, `presence` converts a blank string to `nil`.

```ruby
normalizes :bio, with: ->(value) { value&.strip.presence }

form = Employee::Form.new(bio: "   ")
form.bio  # => nil
```

## Ambient context

Map a field to `Dex.context` to supply a value when the caller omits it.

```ruby
class Order::Form < Dex::Form
  field :locale, :string
  field :currency, :string

  context :locale
  context currency: :default_currency
end

Dex.with_context(locale: "en", default_currency: "USD") do
  form = Order::Form.new(note: "Rush order")
  form.locale    # => "en"
  form.currency  # => "USD"
end
```

Explicit values always win over ambient context. Context references must point to declared fields (or attributes).

## Reading and writing

```ruby
form = Employee::Form.new(name: "Alice", department: "Engineering")

form.name               # => "Alice"
form.department         # => "Engineering"
form.name = "Bob"       # direct setter
form.assign_attributes(department: "Product")  # bulk update
```

## String keys

Forms accept both string and symbol keys.

```ruby
form = Employee::Form.new("name" => "Alice", "department" => "Engineering")
form.name  # => "Alice"
```
