---
description: "Dex::Query reuses a Mongoid customer search to filter orders and list related records."
---

# Composing queries

Several screens search customers by name, email and tier. Define those filters once in a Mongoid query.

## Reusing a customer search

<!-- recipe: customer -->
```ruby
# app/queries/customer/query.rb
class Customer::Query < Dex::Query
  scope { Customer.all }

  prop? :q,    String
  prop? :tier, _Array(String)

  filter :q,    :contains, columns: [:name, :email]
  filter :tier, :in
end
```

Call the same query from each screen.

<!-- example: Example call sites with application-specific region -->
```ruby
Customer::Query.call(q: "acme", tier: %w[gold])
Customer::Query.call(q: "acme", scope: current_region.customers)
```

A subclass can add filters and inherit the original scope, props and sort options.

<!-- recipe: active -->
```ruby
class Customer::ActiveQuery < Customer::Query
  scope { Customer.where(status: "active") }

  prop? :since, Date
  filter(:since) { |scope, value| scope.where(:created_at.gte => value.to_time) }
end
```

## Cross-collection lookup

Find matching customers first, then filter orders by their customer IDs.

<!-- recipe: order -->
```ruby
class Order::Query < Dex::Query
  prop? :customer_name, String
  prop? :status,        String

  scope do
    base = Order.all
    if customer_name.present?
      ids = Customer::Query.call(q: customer_name).pluck(:id)
      base = base.where(:customer_id.in => ids)
    end
    base
  end

  filter :status
end
```

The scope selects orders from matching customers. The separate `status` filter then narrows those orders when a status is present.

## Listing related records

When the page lists a different model, use the results of the first query to restrict the second.

<!-- example: Controller action with application-specific params -->
```ruby
class ReportsController < ApplicationController
  def orders_for_matched_customers
    customer_ids = Customer::Query.call(q: params[:q]).pluck(:id)
    scope = Order.where(customer_id: customer_ids)
    @orders = Order::Query.from_params(params, scope: scope).resolve
  end
end
```

Keep the two queries separate so either can be used on its own. For large result sets, consider how many IDs the application will load into memory.

## Testing

<!-- recipe: test -->
```ruby
class ComposingQueriesTest < Minitest::Test
  def test_reuses_customer_filters
    acme = Customer.create!(name: "Acme", tier: "gold", status: "active")
    Customer.create!(email: "sales@acme.test", tier: "silver", status: "inactive")

    assert_equal 2, Customer::Query.call(q: "acme").count
    assert_equal [acme], Customer::Query.call(q: "acme", tier: ["gold"]).to_a
    assert_equal [acme], Customer::ActiveQuery.call(q: "acme").to_a
    assert_empty Customer::ActiveQuery.call(since: Date.today + 2)
  end

  def test_combines_customer_search_and_order_status
    acme = Customer.create!(name: "Acme")
    other = Customer.create!(name: "Other")
    paid = Order.create!(customer_id: acme.id, status: "paid")
    Order.create!(customer_id: acme.id, status: "open")
    Order.create!(customer_id: other.id, status: "paid")

    orders = Order::Query.call(customer_name: "acme", status: "paid")
    assert_equal [paid], orders.to_a
    assert_equal 2, Order::Query.call(status: "paid").count
    assert_empty Order::Query.call(customer_name: "missing")
  end
end
```
