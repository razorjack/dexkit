---
description: Dex::Query recipe – filter and toggle-sort across an association with joins and a direction-aware sort block on ActiveRecord.
---

# Association filters and sorts

## What it does

Filters and sorts a query by a column on an associated record – orders matched by their customer's name, employees sorted by their department's name. On ActiveRecord this is a `joins`; the filter is a block, and the sort is a [direction-aware block](/query/sorting#custom-sorts) so it stays toggleable.

## Why this is a recipe, not a feature

Association filtering doesn't port cleanly across backends, so it stays out of core. On ActiveRecord it's a join. On Mongoid there are no joins – the same need is met by [`pluck`-and-`IN`](/query/recipes/composing-queries#cross-collection-lookup) for filtering, and by denormalizing the related value onto the document for sorting. A single `association:` option would either work on one backend only or mean something different on each, which breaks Query's one-mental-model promise. The recipe gives ActiveRecord users a clean answer without that cost.

## The filter

A block with a `joins`, matching a column on the associated table:

<!-- recipe: query -->
```ruby
class Order::Query < Dex::Query
  scope { Order.all }

  prop? :customer_name, String

  filter(:customer_name) do |scope, value|
    term = "%#{ActiveRecord::Base.sanitize_sql_like(value)}%"
    scope.joins(:customer)
         .where(Customer.arel_table[:name].matches(term, "\\"))
  end
end
```

## The toggleable sort

A direction-aware sort block receives `(scope, descending)`, so the same sort handles both directions and accepts the `-` prefix:

<!-- recipe: sort -->
```ruby
class Order::Query
  sort(:customer_name) do |scope, descending|
    scope.joins(:customer)
         .order("customers.name" => descending ? :desc : :asc)
  end
end
```

<!-- example: Call illustrated in the tests below -->
```ruby
Order::Query.call(customer_name: "acme", sort: "-customer_name")
```

## `distinct` for has-many

A `joins` across a has-many association can return duplicate rows – one per matching child. Add `distinct` when that's possible:

<!-- recipe: distinct -->
```ruby
class Order::Query
  prop? :line_item_sku, String

  filter(:line_item_sku) do |scope, value|
    scope.joins(:line_items)
         .where(line_items: { sku: value })
         .distinct
  end
end
```

## Or denormalize

If the related value is read often, copy it onto the base table – `orders.customer_name`, kept in sync on write – and use a plain `filter` and `sort` against it. No join, no `distinct`, and it's the portable choice: the same declaration then works on Mongoid too. The join recipe is right when the value changes often or the duplication isn't worth it; denormalization is right when reads dominate.

## Testing

<!-- recipe: test -->
```ruby
class AssociationFiltersTest < ActiveSupport::TestCase
  test "filters and sorts by customer name" do
    a = Order.create!(customer: Customer.create!(name: "Acme A"))
    b = Order.create!(customer: Customer.create!(name: "Acme B"))
    Order.create!(customer: Customer.create!(name: "Other"))

    orders = Order::Query.call(customer_name: "acme", sort: "-customer_name")
    assert_equal [b, a], orders.to_a
    assert_empty Order::Query.call(customer_name: "%")
  end

  test "two matching items return the order once" do
    order = Order.create!(customer: Customer.create!(name: "Acme"))
    2.times { order.line_items.create!(sku: "SKU-1") }
    assert_equal [order], Order::Query.call(line_item_sku: "SKU-1").to_a
    assert_empty Order::Query.call(line_item_sku: "missing")
  end
end
```
