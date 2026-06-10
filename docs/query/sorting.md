---
description: Dex::Query sorting — declare sortable columns, set defaults, and handle user-facing sort params with validated direction toggling.
---

# Sorting

Sorts declare which columns (or custom orderings) are available. At call time, the caller picks one and optionally reverses direction with a `-` prefix.

## Column sorts

```ruby
sort :name, :created_at, :salary
```

Declare multiple columns at once or one at a time. At call time, prefix with `-` for descending:

```ruby
Employee::Query.call(sort: "name")          # ORDER BY name ASC
Employee::Query.call(sort: "-created_at")   # ORDER BY created_at DESC
```

## Custom sorts

For complex ordering that can't be expressed as a single column:

```ruby
sort(:relevance) { |scope| scope.order(Arel.sql("LENGTH(name)")) }
```

Like filter blocks, sort blocks run in instance context, so props are accessible inside them.

Custom sorts cannot use the `-` prefix – the direction is baked into the block. Passing `sort: "-relevance"` raises `ArgumentError`.

## Default sort

Set a default that applies when no sort is provided:

```ruby
sort :name, :created_at, default: "-created_at"
```

The standalone form references an already-declared sort – handy when a subclass only wants a different default:

```ruby
class Employee::RecentQuery < Employee::Query
  sort default: "-created_at"
end
```

One default per class – setting a second one in the same class raises `ArgumentError`, but subclasses can override the inherited default. The default can reference any declared sort, including custom ones (without `-`).

## Introspection

```ruby
Employee::Query.sorts   # => [:name, :created_at, :salary, :relevance]
```

## Validation rules

Sorts are validated at class definition time:

- Duplicate sort names raise `ArgumentError`
- Block sorts require exactly one column name
- Default must reference an existing sort
- Custom sorts can't be used as defaults with `-` prefix

Sort values are validated when the query is built: `new` and `call` raise `ArgumentError` for unknown sorts, while [`from_params`](/query/rails#from-params) drops invalid user input and falls back to the default.
