---
description: Dex::Query recipe – compose queries from reusable sub-searches and cross-collection lookups without opening the closed surface.
---

# Composing queries

## What it does

Builds bigger searches out of smaller ones: a base query reused at many call sites, a filter that draws ids from another collection, an orchestration that lists one model derived from another's results. All three stay inside Query's primitives – no new feature, just composition in the right place.

## Reusable sub-search

These examples use Mongoid. When the same filter composition appears across several screens – a customer search that matches name, email, and tier the same way everywhere – extract it once and reuse it.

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

Every call site shares the declaration:

<!-- example: Example call sites with application-specific region -->
```ruby
Customer::Query.call(q: "acme", tier: %w[gold])
Customer::Query.call(q: "acme", scope: current_region.customers)
```

A screen that needs a little more inherits and adds to it – props, filters, sorts, and the base scope all carry over:

<!-- recipe: active -->
```ruby
class Customer::ActiveQuery < Customer::Query
  scope { Customer.where(status: "active") }

  prop? :since, Date
  filter(:since) { |scope, value| scope.where(:created_at.gte => value.to_time) }
end
```

This is the highest-leverage change in most apps and needs zero new features.

## Cross-collection lookup

On Mongoid there are no joins. The idiom is "filter one collection, pluck ids, match the other". When the result model is narrowed by another collection's search, compose inside the `scope` block – it's `instance_exec`'d, so props are in scope:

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

## Result model differs from the filter model

Sometimes you filter records of one type, then list a related type – find the customers matching a search, then show *their* orders. That's a two-step orchestration, and it belongs in the controller or a service, ending in a scope injection:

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

Query is deliberately not a pipeline engine – single model in, single scope out. Keeping the two-call shape explicit is clearer than hiding a second query inside the first, and `scope:` injection is the clean seam between them.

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
