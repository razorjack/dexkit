---
description: "Dex::Query accepts declared sort names. Define a default order, add tie breakers and let a custom sort handle both directions."
---

# Sorting

Declare the sort names callers can use. Prefix a name with `-` to request descending order.

## Column sorts

```ruby
sort :name, :created_at, :salary
```

You can declare one column at a time or list several together.

```ruby
Employee::Query.call(sort: "name")          # ORDER BY name ASC
Employee::Query.call(sort: "-created_at")   # ORDER BY created_at DESC
```

A column sort replaces any order the `scope` block applies, so the requested column always comes first. Without a sort, the scope's order stays.

```ruby
scope { Employee.order(:name) }
sort :salary

Employee::Query.call                   # ORDER BY name
Employee::Query.call(sort: "-salary")  # ORDER BY salary DESC
```

## Compound sorts

Use `then:` to order records that share a value, for example employees with the same last name.

```ruby
sort :last_seen_at, then: :email           # ORDER BY last_seen_at, email
sort :last_name, then: [:first_name, :id]   # multi-column tiebreak
```

The `-` prefix reverses every column in the group.

```ruby
Employee::Query.call(sort: "-last_name")
# ORDER BY last_name DESC, first_name DESC, id DESC
```

Declare a tie breaker separately if callers should also be able to select it by name. `then:` requires one primary column and cannot be combined with a block.

## Custom sorts

A block can order the scope by a computed expression.

```ruby
sort(:relevance) { |scope| scope.order(Arel.sql("LENGTH(name)")) }
```

Like filter blocks, sort blocks run in instance context, so props are accessible inside them.

A custom sort receives the scope with its order intact. Use `reorder` in the block to replace it.

A one-argument block defines a fixed order. Passing `sort: "-relevance"` to `call` raises `ArgumentError`. To support both directions, give the block a second parameter. Dex passes `true` for descending order.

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

Set a default for callers that omit `sort`.

```ruby
sort :name, :created_at, default: "-created_at"
```

A subclass can choose a different default from the inherited sorts.

```ruby
class Employee::RecentQuery < Employee::Query
  sort default: "-created_at"
end
```

Each class may declare one default. A second declaration on the same class raises `ArgumentError`.

## Reading the current sort

`sort` returns the token, such as `"-salary"`. `sort_name` and `sort_direction` split it for sortable table headers. Both return `nil` when the query has no sort.

```ruby
query = Employee::Query.new(sort: "-salary")
query.sort            # => "-salary"
query.sort_name       # => :salary
query.sort_direction  # => :desc
```

A custom sort without a direction parameter always reports `:asc`.

## Introspection

```ruby
Employee::Query.sorts   # => [:name, :created_at, :salary, :relevance]
```

## Validation rules

Dex checks sort declarations when the class loads.

- Sort names must be non-blank Symbols or Strings and can't start with `-` (the prefix selects descending order at call time)
- Duplicate sort names raise `ArgumentError`, including a name listed twice in one declaration
- Block sorts require exactly one column name, and can't take `then:`
- `then:` entries must be non-blank Symbols or Strings, and pair with exactly one primary column
- Default must be a Symbol or String that references an existing sort, including one added by the same declaration
- A one-argument custom sort can't be a `-` default (direction-aware blocks can)

A declaration is validated as a whole before anything is registered, so `sort :age, :email, default: :unknown` raises without adding `:age` or `:email`.

Sort values are validated when the query is built: `new` and `call` raise `ArgumentError` for unknown sorts, while [`from_params`](/query/rails#from-params) drops invalid user input and falls back to the default.
