---
description: "Dex::Query uses Active Record joins to filter and sort orders by customer details. Handle duplicate rows from has-many associations."
---

# Association filters and sorts

To search orders by customer name, join the customers table in a filter. The sort can use the same association. This example uses Active Record. For Mongoid, see [cross-collection lookup](./composing-queries#cross-collection-lookup).

## The filter

Match the submitted name against the joined table.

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

## Sorting in either direction

The second block argument tells the query whether the caller requested descending order.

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

A join can return one row per matching child. Add `distinct` when each parent should appear once.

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

## Storing the related value

If you search by customer name often, you can store a copy on the order and filter it directly. Decide whether that copy should follow later name changes or preserve the name at checkout.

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
