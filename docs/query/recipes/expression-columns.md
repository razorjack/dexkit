---
description: Dex::Query recipe – accent-insensitive and SQL-function column matching with a custom filter block.
---

# SQL-expression columns

## What it does

Matches against a SQL expression applied to a column rather than the bare column – `unaccent(name)`, `lower(email)`, a computed value. The built-in strategies compare a column directly; when you need a function in between, a block filter is the seam.

## When to reach for it

- **Accent-insensitive search** – "José" should match a query for "Jose".
- **Case folding** the database doesn't do by default.
- Any matching that runs the column through a SQL function before comparing.

## The filter

Enable the PostgreSQL `unaccent` extension first. This example performs an accent-insensitive match using `unaccent`, with the input transliterated and sanitized:

<!-- recipe: query -->
```ruby
class Employee::Query < Dex::Query
  scope { Employee.all }

  prop? :name, String

  filter(:name) do |scope, value|
    term = ActiveRecord::Base.sanitize_sql_like(
      I18n.transliterate(value)
    )
    scope.where("unaccent(name) ILIKE unaccent(?)", "%#{term}%")
  end
end
```

<!-- example: Call illustrated in the test below -->
```ruby
Employee::Query.call(name: "jose")   # matches "José Martínez"
```

`I18n.transliterate` folds the user's input ("José" → "Jose"), `unaccent` folds the column, and `sanitize_sql_like` keeps `%` and `_` literal. The block nil-skips like any optional prop, so an empty field drops the clause.

## Mongoid

Mongoid has no SQL functions, so the equivalent is storing a normalized value on the document and matching it as a plain column. Add a `name_normalized` field, transliterate on write, and use a built-in `:contains` filter against it. That's the denormalization tradeoff – cheap reads, a little write-time work – and it's the portable choice when the match runs often.

## Testing

<!-- recipe: test -->
```ruby
class EmployeeSearchTest < ActiveSupport::TestCase
  test "folds accents and treats wildcards literally" do
    jose = Employee.create!(name: "José Martínez")
    Employee.create!(name: "Alice")
    assert_equal [jose], Employee::Query.call(name: "jose").to_a
    assert_empty Employee::Query.call(name: "jo_e")
    assert_empty Employee::Query.call(name: "%")
  end
end
```
