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

## Compound sorts

A sort often needs a stable tiebreaker – "by last activity, then by email" or "by last name, then first name, then id". Declare the tiebreak columns with `then:`. They travel with the primary sort and inherit its direction:

```ruby
sort :last_seen_at, then: :email           # ORDER BY last_seen_at, email
sort :last_name, then: [:first_name, :id]   # multi-column tiebreak
```

The `-` prefix flips the whole group:

```ruby
Employee::Query.call(sort: "-last_name")
# ORDER BY last_name DESC, first_name DESC, id DESC
```

Tiebreak columns aren't independently selectable sorts – they don't show up in `sorts` and you can't sort by them directly. `then:` takes exactly one primary column and can't combine with a block (a block owns its full ordering).

## Custom sorts

For complex ordering that can't be expressed as columns:

```ruby
sort(:relevance) { |scope| scope.order(Arel.sql("LENGTH(name)")) }
```

Like filter blocks, sort blocks run in instance context, so props are accessible inside them.

A one-argument block bakes its direction in and rejects the `-` prefix – passing `sort: "-relevance"` raises `ArgumentError`. When a sort needs to toggle direction (and a single column won't do, say it requires a join or a computed expression), declare a second parameter. The block then receives `(scope, descending)` and the `-` prefix becomes valid:

```ruby
sort(:author_name) do |scope, descending|
  scope.joins(:author).order("authors.name" => descending ? :desc : :asc)
end
```

```ruby
Employee::Query.call(sort: "author_name")    # authors.name ASC
Employee::Query.call(sort: "-author_name")   # authors.name DESC
```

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

One default per class – setting a second one in the same class raises `ArgumentError`, but subclasses can override the inherited default. The default can reference any declared sort. A `-` default works for column sorts, compound sorts, and direction-aware blocks; only a one-argument custom block rejects it.

## Introspection

```ruby
Employee::Query.sorts   # => [:name, :created_at, :salary, :relevance]
```

## Validation rules

Sorts are validated at class definition time:

- Duplicate sort names raise `ArgumentError`
- Block sorts require exactly one column name, and can't take `then:`
- `then:` entries must be Symbols or Strings, and pair with exactly one primary column
- Default must reference an existing sort
- A one-argument custom sort can't be a `-` default (direction-aware blocks can)

Sort values are validated when the query is built: `new` and `call` raise `ArgumentError` for unknown sorts, while [`from_params`](/query/rails#from-params) drops invalid user input and falls back to the default.
