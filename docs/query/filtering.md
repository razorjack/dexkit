---
description: Dex::Query filtering — built-in strategies for common patterns like equals, contains, and range, plus custom filter blocks.
---

# Filtering

Filters connect props to query conditions. Each filter references a prop by name and applies a strategy (or a custom block) to narrow the scope.

## Built-in strategies

| Strategy | SQL equivalent | Example |
|---|---|---|
| `:eq` (default) | `= value` | `filter :status` |
| `:not_eq` | `!= value` | `filter :status, :not_eq` |
| `:contains` | `LIKE %value%` | `filter :name, :contains` |
| `:starts_with` | `LIKE value%` | `filter :name, :starts_with` |
| `:ends_with` | `LIKE %value` | `filter :name, :ends_with` |
| `:gt` | `> value` | `filter :salary, :gt` |
| `:gte` | `>= value` | `filter :salary_min, :gte, column: :salary` |
| `:lt` | `< value` | `filter :salary, :lt` |
| `:lte` | `<= value` | `filter :salary_max, :lte, column: :salary` |
| `:in` | `IN (values)` | `filter :roles, :in, column: :role` |
| `:not_in` | `NOT IN (values)` | `filter :excluded, :not_in, column: :role` |

String strategies (`:contains`, `:starts_with`, `:ends_with`) are case-insensitive. Wildcards in user input are auto-sanitized – no manual escaping needed.

The adapter is auto-detected from the scope: ActiveRecord uses Arel `matches` (LIKE), Mongoid uses case-insensitive regex. Mongoid association scopes/proxies are normalized to `Mongoid::Criteria`, so scopes like `current_user.posts` work with built-in filters too.

## Column mapping

When the prop name doesn't match the database column, use `column:`:

```ruby
class Order::Query < Dex::Query
  scope { Order.all }

  prop? :total_min, Integer
  prop? :total_max, Integer

  filter :total_min, :gte, column: :total
  filter :total_max, :lte, column: :total
end
```

Multiple filters can target the same column – they compose as AND conditions.

## Multiple columns (OR)

To match one value across several columns – a search box that hits name, email, and nickname, or an id that lives in either of two foreign keys – use `columns:`:

```ruby
class Employee::Query < Dex::Query
  scope { Employee.all }

  prop? :q, String
  filter :q, :contains, columns: [:name, :email, :nickname]
end
```

`Employee::Query.call(q: "ali")` generates `name ILIKE '%ali%' OR email ILIKE '%ali%' OR nickname ILIKE '%ali%'`. The filter owns the per-column wildcard sanitization and the OR composition – Arel `.or` on ActiveRecord, `any_of` on Mongoid – so the same declaration works on both backends.

It works with any positive-match strategy:

```ruby
filter :owner, :eq, columns: [:owner_id, :delegate_id]
filter :ids,   :in, columns: [:primary_id, :secondary_id]
```

Allowed strategies are `:eq`, `:contains`, `:starts_with`, `:ends_with`, `:in`, `:gt`, `:gte`, `:lt`, and `:lte`. The negation strategies `:not_eq` and `:not_in` are rejected with `columns:` – "not across columns" is ambiguous (neither matches vs not both), so spell those out with a [custom block](#custom-blocks). `columns:` can't be combined with `column:` or a block, and the value still nil-skips (and empty-`:in`-skips) exactly like a single-column filter.

## Custom blocks

For anything the built-in strategies can't express, use a block. The block receives the current scope and the prop value, and runs in instance context – other props are accessible inside it:

```ruby
prop? :search, String
filter(:search) do |scope, value|
  sanitized = ActiveRecord::Base.sanitize_sql_like(value)
  scope.where("name LIKE ? OR email LIKE ?", "%#{sanitized}%", "%#{sanitized}%")
end
```

::: warning
Built-in strategies sanitize LIKE wildcards automatically. Block filters don't – sanitize manually when using raw LIKE patterns.
:::

## Nil skipping

Optional props (`prop?`) automatically skip their filter when the value is nil. No conditional logic needed. The check uses the prop as the current class declares it, so a subclass that makes an inherited prop optional also makes the inherited filter optional:

```ruby
prop? :status, String
filter :status              # skipped entirely when status is nil
```

`:in` and `:not_in` also skip when the value is an empty array – querying `WHERE role IN ()` is never useful.

Block filters skip on `nil` too, but not on an empty collection – the block owns its logic, so an empty array still runs it. When a block reads an array prop, guard it yourself:

```ruby
filter(:tags) do |scope, values|
  next scope if values.blank?
  scope.where(id: Tagging.where(tag: values).select(:taggable_id))
end
```

## Block filters returning nil

If a block filter returns `nil`, the scope is preserved unchanged. This is useful for conditional logic inside the block:

```ruby
filter(:search) do |scope, value|
  scope.where("name LIKE ?", "%#{value}%") if value.length >= 3
end
```

## Validation rules

Filters are validated at class definition time:

- Filter names and `column:` must be non-blank Symbols or Strings
- Every filter must reference a declared prop with the same name
- Strategy must be one of the built-in strategies (or use a block instead)
- A filter uses a strategy or a block, never both – combining them raises `ArgumentError`
- `columns:` must be a non-empty array of column names, can't pair with `column:` or a block, and only accepts positive-match strategies (`:not_eq` / `:not_in` raise)
- Duplicate filter names raise `ArgumentError`
