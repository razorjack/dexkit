---
description: "Dex::Operation guards check business rules before the transaction starts. Use callable to inspect all failures without running perform."
---

# Guards

A guard stops an operation when its block returns a truthy value. Name the guard after the error the caller should receive. For example, `:out_of_stock` applies when the product is unavailable.

## Basic usage

```ruby
class Order::Place < Dex::Operation
  prop :customer, _Ref(Customer)
  prop :product, _Ref(Product)
  prop :quantity, _Integer(1..)

  guard :out_of_stock, "Product must be in stock" do
    !product.in_stock?
  end

  guard :credit_exceeded, "Customer has exceeded credit limit" do
    customer.credit_remaining < product.price * quantity
  end

  def perform
    Order.create!(customer: customer, product: product, quantity: quantity)
  end
end
```

## Dependencies between guards

Use `requires:` when a check makes sense only after another guard has passed.

```ruby
class Employee::Transfer < Dex::Operation
  prop :employee, _Ref(Employee)
  prop :department, _Ref(Department)

  guard :inactive_employee, "Employee must be active" do
    !employee.active?
  end

  guard :same_department, "Employee is already in this department",
    requires: :inactive_employee do
    employee.department == department
  end
end
```

For an inactive employee, Dex reports `:inactive_employee` and skips the department comparison.

A guard can depend on several earlier guards.

```ruby
guard :invalid_transfer, "Source and target must use same currency",
  requires: [:missing_source, :missing_target] do
  source.currency != target.currency
end
```

## Execution model

Dex evaluates guards in declaration order before `perform`. It collects failures from all independent guards and skips any guard whose prerequisites failed.

## Checking guards with callable?

Call `callable?` to check every guard or pass the name of a specific guard.

```ruby
Order::Place.callable?(
  customer: customer, product: product, quantity: 2
)
# => true or false

# Check a specific guard
Order::Place.callable?(
  :out_of_stock,
  product: product, customer: customer, quantity: 2
)
# => true (this guard passes) or false (this guard fires)
```

A skipped guard also returns `false` when you ask about it by name.

## Inspecting failures with callable

`callable` returns `Ok` if all guards pass. Otherwise `Err` reports the first failure and lists all failures in `details`.

```ruby
result = Order::Place.callable(
  customer: customer, product: product, quantity: 2
)

result.ok?      # => false
result.code     # => :out_of_stock (first failure)
result.message  # => "Product must be in stock"
result.details
# => [
#   { guard: :out_of_stock,
#     message: "Product must be in stock" },
#   { guard: :credit_exceeded,
#     message: "Customer has exceeded credit limit" }
# ]
```

On a normal call, `rescue_from` can convert exceptions raised by guards. When you inspect a guard with `callable`, `callable?` or `explain`, those exceptions propagate.

These methods skip the operation's transaction, callbacks and `perform`. They still build the instance and run your checks. A reference can load a record and a guard can query the database. Keep guard blocks free of writes. See [Explain](/operation/explain) to inspect the inputs and settings too.

## UI patterns

These examples assume the caller has already checked permission. Use `executable?` if the button also depends on [authorization](/operation/authorization).

### Show or hide a button

```erb
<% if Order::Place.callable?(customer: @customer, product: @product, quantity: 1) %>
  <%= button_to "Place Order", orders_path %>
<% end %>
```

### Disabled button with reason

```erb
<% check = Order::Place.callable(customer: @customer, product: @product, quantity: 1) %>

<% if check.ok? %>
  <%= button_to "Place Order", orders_path, class: "btn-primary" %>
<% else %>
  <span class="btn-disabled" title="<%= check.message %>">Place Order</span>
<% end %>
```

### Show all blockers

```erb
<% check = Order::Place.callable(customer: @customer, product: @product, quantity: 1) %>
<% unless check.ok? %>
  <ul class="blockers">
    <% check.details.each do |failure| %>
      <li><%= failure[:message] %></li>
    <% end %>
  </ul>
<% end %>
```

### API controller

```ruby
def create
  check = Order::Place.callable(
    customer: @customer,
    product: @product,
    quantity: params[:quantity]
  )

  unless check.ok?
    return render(
      json: { error: check.code, message: check.message },
      status: :unprocessable_entity
    )
  end

  result = Order::Place.new(
    customer: @customer,
    product: @product,
    quantity: params[:quantity]
  ).call
  render json: result
end
```

## Permissions and business rules

Use `authorize` to decide whether this user may place an order. Use guards to check stock and credit. A denial raises `Dex::NotAuthorized`. A guard failure returns `Err` from `call`. Checking guards alone can reveal details about an order, so check permission before showing the reasons.

## Guards auto-declare errors

A guard declares its own error code. You can also use that code inside `perform`.

```ruby
guard :out_of_stock do
  !product.in_stock?
end

def perform
  # valid – :out_of_stock was auto-declared by the guard
  error!(:out_of_stock, "sold out mid-checkout") if stock_changed?
end
```

Because a guard declares an error code, adding your first guard switches `error!` into strict mode – from then on `error!` rejects any undeclared code. See [Errors](/operation/errors#declared-error-codes).

## Contract introspection

The contract lists guard codes in both `errors` and `guards`.

```ruby
contract = Order::Place.contract

contract.errors  # => [:out_of_stock, :credit_exceeded]
contract.guards
# => [
#   { name: :out_of_stock,
#     message: "Product must be in stock",
#     requires: [] },
#   { name: :credit_exceeded,
#     message: "...",
#     requires: [] }
# ]
```

## Inheritance

Parent guards run before new guards declared in a subclass.

```ruby
class Order::Operation < Dex::Operation
  guard :suspended_customer, "Customer account is suspended" do
    customer.suspended?
  end
end

class Order::Cancel < Order::Operation
  guard :already_shipped, "Cannot cancel a shipped order" do
    order.shipped?
  end
end

# Both guards run: :suspended_customer first, then :already_shipped
```

Redeclaring a guard in a subclass replaces its block and keeps its position.

```ruby
class Order::Cancel < Order::Operation
  # Override the inherited :suspended_customer guard with different logic
  guard :suspended_customer do
    customer.suspended? && !customer.grace_period?
  end
end
```

## Pipeline position

The default pipeline runs guards inside the result layer, before the transaction.

```
trace > result > guard > transaction > rescue > callbacks > perform
```

Guard failures are caught by `result` (normal `error!` behavior). If a guard block itself raises, `rescue_from` still applies – the exception is converted to the mapped error before it leaves the guard layer, so it comes back as an `Err` just like an exception from `perform`. Callbacks don't fire when a guard fails – the operation was rejected, not attempted.

## DSL validation

Dex checks the declaration as the class loads.

- **code** must be a Symbol
- **block** is required
- **`requires:`** must reference previously declared guard names (typos and forward references raise `ArgumentError`)
- Duplicate guard names within one class raise `ArgumentError`. A subclass may redeclare an inherited guard to override it – it keeps the parent's position, so its `requires:` can only name guards that run before that position
