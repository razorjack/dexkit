---
description: "Dex::Query calls an existing full-text search scope from a filter. Test PostgreSQL search together with other filters."
---

# Full-text search as a filter

If your model already defines a full-text search, call it on the current scope in a filter block. This preserves conditions from earlier filters.

## The filter

<!-- recipe: query -->
```ruby
class Product::Query < Dex::Query
  scope { Product.all }

  prop? :q,        String
  prop? :category, String

  filter(:q) { |scope, term| scope.merge(Product.full_text(term)) }
  filter :category
end
```

The model stores a PostgreSQL `tsvector` in `search_vector`. Populate it from `name` using `to_tsvector` with the same configuration as `plainto_tsquery`.

<!-- recipe: model -->
```ruby
class Product < ApplicationRecord
  scope :full_text, ->(term) {
    where("search_vector @@ plainto_tsquery(?)", term)
  }
end
```

<!-- example: Call illustrated in the test below -->
```ruby
Product::Query.call(q: "wireless headphones", category: "audio")
```

When `q` is `nil`, Dex skips the optional filter. The other filters still apply.

## Sanitizing

If you replace full-text search with a custom `LIKE` expression, escape wildcard characters as well as binding the value.

<!-- example: Alternative LIKE implementation -->
```ruby
filter(:q) do |scope, term|
  pattern = "%#{ActiveRecord::Base.sanitize_sql_like(term)}%"
  scope.where("name LIKE ?", pattern)
end
```

The `full_text` scope above already binds the search term.

## Testing

<!-- recipe: test -->
```ruby
class ProductSearchTest < ActiveSupport::TestCase
  test "combines token search and category" do
    match = Product.create!(name: "Headphones, wireless", category: "audio")
    Product.create!(name: "Wireless speaker", category: "audio")
    Product.create!(name: "Wireless headphones", category: "sale")

    results = Product::Query.call(q: "wireless headphones", category: "audio")
    assert_equal [match], results.to_a
    assert_equal 2, Product::Query.call(category: "audio").count
  end
end
```
