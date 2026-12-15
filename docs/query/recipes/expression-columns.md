---
description: "Dex::Query uses PostgreSQL unaccent to match names with or without accents. Compare a normalized field in Mongoid."
---

# SQL-expression columns

To match “José” when the user types “Jose”, normalize both sides of the comparison. Enable the PostgreSQL `unaccent` extension first.

## The filter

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

`I18n.transliterate` converts the search term and `unaccent` converts the stored name. Check that they agree for the characters your application supports.

## Mongoid

With Mongoid, store a normalized value on each document and update it when the name changes. Apply the same conversion to the search term.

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
