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

A Postgres accent-insensitive match using `unaccent`, with the input transliterated and sanitized:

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

```ruby
Employee::Query.call(name: "jose")   # matches "José Martínez"
```

`I18n.transliterate` folds the user's input ("José" → "Jose"), `unaccent` folds the column, and `sanitize_sql_like` keeps `%` and `_` literal. The block nil-skips like any optional prop, so an empty field drops the clause.

## Mongoid

Mongoid has no SQL functions, so the equivalent is storing a normalized value on the document and matching it as a plain column. Add a `name_normalized` field, transliterate on write, and use a built-in `:contains` filter against it. That's the denormalization tradeoff – cheap reads, a little write-time work – and it's the portable choice when the match runs often.

## A note on the future

This is one app, one column today. If functional matching recurs, the natural core primitive is an `expression:` option that lets a built-in strategy target a SQL expression instead of a bare column, so `:contains` could apply to `unaccent(name)` directly. It's deliberately deferred – the block covers the case without widening the surface, and real demand should justify an adapter-specific option before it lands.
