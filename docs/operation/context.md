---
description: "Dex.with_context supplies default prop values within a block. Map a context key to a prop or pass the value directly."
---

# Ambient Context

When several calls need the same locale or customer, set the value once for the request. Each class declares which values it reads. For the identity used in permission checks, use [`Dex.with_actor`](/operation/authorization).

## Setting context

Set the context in middleware or a controller's `around_action`.

```ruby
class ApplicationController < ActionController::Base
  around_action :set_dex_context

  private

  def set_dex_context(&block)
    Dex.with_context(
      current_customer: current_customer,
      locale: I18n.locale, &block
    )
  end
end
```

Context belongs to the current fiber. Set it in each new execution context that needs it. Dex restores the previous values when the block exits, including after an exception.

## Declaring context on an operation

Declare the props first, then map them to context keys.

```ruby
class Order::Place < Dex::Operation
  prop :product, _Ref(Product)
  prop :customer, _Ref(Customer)

  context customer: :current_customer

  def perform
    Order.create!(product: product, customer: customer)
  end
end
```

Now `Order::Place.new(product: product).call` auto-fills `customer` from `Dex.context[:current_customer]`.

### Matching names

When the names match, supply the key once.

```ruby
prop :locale, Symbol
context :locale   # shorthand for locale: :locale
```

### Mixed forms

```ruby
context :locale, customer: :current_customer
```

### Multiple calls

Each declaration adds mappings.

```ruby
context :locale
context customer: :current_customer
```

## Resolution order

Dex looks up each argument when it builds the instance.

1. **Explicit kwarg** – `Order::Place.new(customer: admin).call` always wins
2. **Ambient context** – `Dex.context[:current_customer]`
3. **Prop default** – if `prop?` or `default:`
4. **Nothing** – `ArgumentError: missing keyword` for required props

Tests can pass explicit arguments without setting context.

```ruby
Order::Place.new(product: product, customer: customer).call
```

## Optional props

```ruby
prop? :tenant, _Ref(Tenant)
context tenant: :current_tenant
```

If ambient context has `:current_tenant`, it fills in. If not, `tenant` is nil.

An explicit `nil` overrides a prop default. Omit the tenant key to keep the default when middleware cannot find a tenant.

```ruby
ctx = { locale: I18n.locale }
ctx[:current_tenant] = current_tenant if current_tenant
Dex.with_context(**ctx) do
  # operations here
end
```

## Nesting

Nested blocks add to the outer context and can replace individual values until the block exits.

```ruby
Dex.with_context(current_customer: admin, locale: :en) do
  Dex.with_context(locale: :fr) do
    # context: { current_customer: admin, locale: :fr }
  end
  # context: { current_customer: admin, locale: :en }
end
```

## Snapshots

Dex copies and freezes hashes, arrays and strings when you enter `with_context`. Changing the original data later leaves the context unchanged. Use `dup` before editing a frozen value.



Models and other objects remain shared. `Dex.context[:current_customer]` returns the same record you supplied. A `HashWithIndifferentAccess` keeps its lookup behavior.

## Nested operations

Nested operations can read the same context.

```ruby
class Order::PlaceAndNotify < Dex::Operation
  prop :product, _Ref(Product)
  prop :customer, _Ref(Customer)
  context customer: :current_customer

  def perform
    order = Order::Place.new(product: product).call   # inherits current_customer
    Notification::Send.new(order: order).call          # same
    order
  end
end
```

## Guards

A guard reads a prop the same way whether its value came from an argument or from context.

```ruby
class Order::Place < Dex::Operation
  prop :product, _Ref(Product)
  prop :customer, _Ref(Customer)
  context customer: :current_customer

  guard :suspended, "Suspended customers cannot place orders" do
    customer.suspended?
  end

  def perform
    Order.create!(product: product, customer: customer)
  end
end
```

You can check the same guards within a context block.

```ruby
Dex.with_context(current_customer: customer) do
  Order::Place.callable?(product: product)
end

# Or pass explicitly:
Order::Place.callable?(product: product, customer: admin)
```

## Events

An event captures context values when you build it. Publishing the event later keeps those values.

```ruby
class Order::Placed < Dex::Event
  prop :order_id, Integer
  prop :customer, _Ref(Customer)
  context customer: :current_customer
end

Dex.with_context(current_customer: customer) do
  Order::Placed.publish(order_id: 1)   # customer captured from context
end
```

See [Event Publishing](/event/publishing) for more.

## Introspection

```ruby
Order::Place.context_mappings
# => { customer: :current_customer }
```

## Inheritance

Subclasses inherit mappings and can add their own.

```ruby
class Operation < Dex::Operation
  prop :customer, _Ref(Customer)
  context customer: :current_customer
end

class Order::Place < Operation
  prop :locale, Symbol
  context :locale   # adds to parent's mappings
end

Order::Place.context_mappings
# => { customer: :current_customer, locale: :locale }
```
