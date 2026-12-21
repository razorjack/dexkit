---
description: "Dex::Query filters apply conditions to a scope. Match one or several columns, or write a custom filter block."
---

# Filtering

Each filter uses the value of a declared prop. For example, a `name` filter can require an exact match or look for a substring.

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

The string strategies escape wildcard characters in the input. Active Record uses Arel's `matches`, so case sensitivity depends on the database and collation. Mongoid uses a case-insensitive regular expression.

## Column mapping

Use `column:` when the prop and column have different names.

```ruby
class Order::Query < Dex::Query
  scope { Order.all }

  prop? :total_min, Integer
  prop? :total_max, Integer

  filter :total_min, :gte, column: :total
  filter :total_max, :lte, column: :total
end
```

Separate filters on the same column must all match.

## Multiple columns (OR)

Use `columns:` to search several columns with one field.

```ruby
class Employee::Query < Dex::Query
  scope { Employee.all }

  prop? :q, String
  filter :q, :contains, columns: [:name, :email, :nickname]
end
```

`Employee::Query.call(q: "ali")` matches an employee if the name, email or nickname contains `ali`. Dex combines the comparisons with OR using Arel in Active Record and `any_of` in Mongoid.

The same option works for equality and membership.

```ruby
filter :owner, :eq, columns: [:owner_id, :delegate_id]
filter :ids,   :in, columns: [:primary_id, :secondary_id]
```

`columns:` accepts `:eq`, `:contains`, `:starts_with`, `:ends_with`, `:in`, `:gt`, `:gte`, `:lt` and `:lte`. For a negative condition, use a [block](#custom-blocks) to specify whether one or all columns must differ.

## Custom blocks

A block receives the current scope and can read the query's props. Return the updated scope.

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

Dex skips the filter for an optional prop whose value is `nil`.

```ruby
prop? :status, String
filter :status              # skipped entirely when status is nil
```

For an optional prop, every filter also skips an empty Array or Set. A multi-select with nothing chosen leaves the search unrestricted by that field, so the block only sees a non-empty selection.

```ruby
prop? :tags, _Array(String)

filter(:tags) do |scope, values|
  scope.where(id: Tagging.where(tag: values).select(:taggable_id))
end
```

A required prop's empty list reaches the block, which decides what it means. Declare the prop with `prop` when an empty list should match no records.

```ruby
prop :ids, _Array(Integer)
filter(:ids) { |scope, ids| scope.where(id: ids) }   # [] matches nothing
```

`:in` and `:not_in` skip an empty list for any prop.

## Block filters returning nil

A filter block that returns `nil` leaves the current scope unchanged.

```ruby
filter(:search) do |scope, value|
  scope.where("name LIKE ?", "%#{value}%") if value.length >= 3
end
```

## Validation rules

Dex checks each declaration when the class loads.

- Filter names and `column:` must be non-blank Symbols or Strings
- Every filter must reference a declared prop with the same name
- Strategy must be one of the built-in strategies (or use a block instead)
- A filter uses a strategy or a block, never both – combining them raises `ArgumentError`
- `columns:` must be a non-empty array of column names, can't pair with `column:` or a block, and only accepts positive-match strategies (`:not_eq` / `:not_in` raise)
- Duplicate filter names raise `ArgumentError`
