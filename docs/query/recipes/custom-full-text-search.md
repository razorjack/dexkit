---
description: Dex::Query recipe – wrap a model's existing full-text or tokenized search scope as a single Query filter block.
---

# Full-text search as a filter

## What it does

When a model already owns its search algorithm – a tokenized scope, a Postgres trigram index, an Elasticsearch bridge – the Query filter is a one-line adapter. Query owns the input boundary (param extraction, coercion, nil-skipping); the model owns the matching.

## When to reach for it

- The model has a `scope :search` (or a class method) you want to expose through a query.
- The matching is more than `LIKE` – stemming, ranking, fuzzy matching, an external index.
- You want the search input to live in the same declarative surface as the other filters and sorts.

## The filter

Wrap the existing scope with a block filter. The block receives the current scope and the prop value, so `merge` folds the model's search relation into the query:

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

The model uses a PostgreSQL `tsvector` column called `search_vector`, populated from `name` with `to_tsvector` using the same configuration as `plainto_tsquery`:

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

The `:q` filter nil-skips like any optional prop, so an empty search box drops the clause and the other filters still apply.

## Why a block, not a strategy

The built-in `:contains` strategy is a portable `LIKE %term%`. A real full-text search is database-specific and already lives on the model – wrapping it keeps the algorithm in one place and out of the query. Query doesn't try to own ranking or tokenization; it owns the boundary and hands the term off.

## Sanitizing

Built-in strategies sanitize `LIKE` wildcards for you. If you replace the full-text filter with a `LIKE` filter, escape the pattern yourself:

<!-- example: Alternative LIKE implementation -->
```ruby
filter(:q) do |scope, term|
  pattern = "%#{ActiveRecord::Base.sanitize_sql_like(term)}%"
  scope.where("name LIKE ?", pattern)
end
```

When you delegate to a model scope that already parameterizes its query (like `full_text` above), there's nothing to sanitize – the bound parameter handles it.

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
