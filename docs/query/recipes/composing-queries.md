---
description: "Dex::Query reuses a Mongoid customer search to filter orders, nest one query inside another and list related records."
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

## A query as a prop

A report can hold a whole customer search instead of copying its props. Declare the customer query as a prop and build it from the same params.

<!-- recipe: nested -->
```ruby
class Order::ByCustomerQuery < Dex::Query
  param_key :report

  prop :customers, Customer::Query
  prop? :status, String

  scope do
    Order.where(:customer_id.in => customers.resolve.pluck(:id))
  end

  filter :status

  def self.from_params(params, **options)
    key = model_name.param_key
    fields = params[key] || params[key.to_sym] || params
    super(params, customers: Customer::Query.from_params(fields), **options)
  end

  def to_params
    super.except(:customers).merge(customers.to_params)
  end
end
```

The form sends `report[q]`, `report[tier][]` and `report[status]`. `from_params` hands the customer query the same fields, so `q` and `tier` reach it while `status` stays with the order query. `to_params` flattens both back into one set of fields for pagination links. Use `with` to derive a variant:

<!-- example: Variant of the nested query illustrated in the tests below -->
```ruby
report = Order::ByCustomerQuery.from_params(params)
report.with(customers: report.customers.with(tier: ["gold"]))
```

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

  def test_builds_a_nested_query_from_the_same_params
    acme = Customer.create!(name: "Acme", tier: "gold")
    globex = Customer.create!(name: "Acme Globex", tier: "silver")
    paid = Order.create!(customer_id: acme.id, status: "paid")
    Order.create!(customer_id: acme.id, status: "open")
    other = Order.create!(customer_id: globex.id, status: "paid")

    params = ActiveSupport::HashWithIndifferentAccess.new(
      report: { q: "acme", status: "paid" }
    )
    report = Order::ByCustomerQuery.from_params(params)
    assert_equal [paid, other].sort_by(&:id), report.resolve.to_a.sort_by(&:id)
    assert_equal({ status: "paid", q: "acme" }, report.to_params)

    gold = report.with(customers: report.customers.with(tier: ["gold"]))
    assert_equal [paid], gold.resolve.to_a
    assert_equal({ status: "paid", q: "acme", tier: ["gold"] }, gold.to_params)

    missing = params.deep_merge(report: { q: "missing" })
    assert_empty Order::ByCustomerQuery.from_params(missing).resolve

    symbols = { report: { q: "acme", tier: ["gold"], status: "paid" } }
    assert_equal [paid], Order::ByCustomerQuery.from_params(symbols).resolve.to_a
  end
end
```
