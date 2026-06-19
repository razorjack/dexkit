---
description: Dex::Query recipe – compose queries from reusable sub-searches and cross-collection lookups without opening the closed surface.
---

# Composing queries

## What it does

Builds bigger searches out of smaller ones: a base query reused at many call sites, a filter that draws ids from another collection, an orchestration that lists one model derived from another's results. All three stay inside Query's primitives – no new feature, just composition in the right place.

## Reusable sub-search

The most common cleanup. When the same filter composition appears across several screens – a customer search that matches name, email, and tier the same way everywhere – extract it once and reuse it.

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

```ruby
Customer::Query.call(q: "acme", tier: %w[gold])
Customer::Query.call(q: "acme", scope: current_region.customers)
```

A screen that needs a little more inherits and adds to it – props, filters, sorts, and the base scope all carry over:

```ruby
class Customer::ActiveQuery < Customer::Query
  scope { Customer.where(status: "active") }

  prop? :since, Date
  filter(:since) { |scope, value| scope.where("created_at >= ?", value) }
end
```

This is the highest-leverage change in most apps and needs zero new features.

## Cross-collection lookup

On Mongoid there are no joins. The idiom is "filter one collection, pluck ids, match the other". When the result model is narrowed by another collection's search, compose inside the `scope` block – it's `instance_exec`'d, so props are in scope:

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
    base.where(status_scope)
  end

  filter :status

  private

  def status_scope
    status ? { status: status } : {}
  end
end
```

Why this stays out of core: the sub-search depends on a single prop, but a multi-prop-to-one-subquery shape can't decompose into independent filters. Each filter nil-skips on its own, so a single absent prop would wrongly drop the whole sub-search. The `scope` block is the one place that sees all the props together, which makes it the correct composition point.

## Result model differs from the filter model

Sometimes you filter records of one type, then list a related type – find the customers matching a search, then show *their* orders. That's a two-step orchestration, and it belongs in the controller or a service, ending in a scope injection:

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
