---
description: Dex::Operation guards — declare named preconditions that run before perform, with introspection for views and controllers.
---

# Guards

Guards are named precondition checks declared inline on an operation. They detect **threats** – conditions under which the operation should not proceed. The guard name is the error code, and the block detects the bad state. Truthy means the threat is present and the operation fails.

This follows the same mental model as Ruby's `raise`:

```ruby
raise "Out of stock" if !product.in_stock?
error!(:out_of_stock) if !product.in_stock?
guard :out_of_stock, "Product must be in stock" do !product.in_stock? end
```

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

The guard name is the error code. The message is the human-readable description. The block detects the threat – return `true` (or any truthy value) to block execution.

## Name guards as failure modes

Because the guard name becomes the error code, guards must be named for what goes wrong, not for the precondition that should hold. `:out_of_stock` reads correctly at the call site; `:available_stock` reads backwards.

```ruby
# Wrong – :available_stock fires when product is OUT of stock.
# Callers see Err(code: :available_stock) for the no-stock case.
guard :available_stock, "Product must be in stock" do
  !product.in_stock?
end

# Right – code matches the failure.
guard :out_of_stock, "Product must be in stock" do
  !product.in_stock?
end
```

The block always detects the threat (truthy = threat present). The name must describe that threat, not its opposite. If you find yourself writing `guard :active_employee { !employee.active? }`, rename to `:inactive_employee`. The rule of thumb: read the guard name with "raised when …" in front of it – if that sentence describes the failure, the name is right.

## Dependencies between guards

When guards depend on each other, use `requires:` to skip dependent guards when a dependency fails:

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

If the employee is inactive, only `:inactive_employee` is reported. `:same_department` is skipped entirely – not run, not reported.

Multiple dependencies:

```ruby
guard :invalid_transfer, "Source and target must use same currency",
  requires: [:missing_source, :missing_target] do
  source.currency != target.currency
end
```

## Execution model

- Guards run in declaration order, before `perform`
- All independent guards run – failures are collected, not short-circuited
- Guards whose `requires:` dependencies failed are skipped
- The result reports all root-cause failures, not cascading noise

## callable? – can this operation run?

Check whether guards pass without actually running the operation:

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

A guard whose `requires:` dependency failed is skipped – it never runs. `callable?(:that_guard)` returns `false` for a skipped guard, since the operation can't reach it.

## callable – rich result

Returns an `Ok` or `Err` with all failure details:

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

`callable` bypasses the pipeline entirely – no locks, no transactions, no callbacks. It's cheap and side-effect-free.

For a richer report that includes guards plus context and all other settings, see [Explain](/operation/explain).

## UI patterns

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

## Guards are not authorization

Guards answer a feasibility question: "can this run for these inputs?" – business preconditions about the current state of the world. Stock levels, credit limits, lifecycle states. They know nothing about who is calling.

"May *this caller* do this?" is a different question with a different answer path – identity, policies, and denial semantics. That's the `authorize` DSL, covered in [Authorization](/operation/authorization). Keep access control there and feasibility here: a guard failure is an `Err` the caller can pattern-match; a denial raises `Dex::NotAuthorized` and never becomes a business result.

## Guards auto-declare errors

A guard implicitly registers its name as an error code – no separate `error :unauthorized` needed. It also carries the guard's message, so `error!(:guard_code)` from `perform` inherits the guard's copy unless an `error :guard_code, "…"` declaration gives a message, which takes precedence. A guard declared without a message fails with the declared message, or with the code. See [Default messages](/operation/errors#default-messages). The guard code is usable with `error!` in `perform`:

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

Guard codes appear in both `contract.errors` and `contract.guards`:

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

Guards inherit from the parent class. Parent guards run first, child guards are appended:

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

A subclass can redeclare an inherited guard to override it. The child's block replaces the parent's, and the guard keeps the parent's evaluation position – it isn't moved to the end:

```ruby
class Order::Cancel < Order::Operation
  # Override the inherited :suspended_customer guard with different logic
  guard :suspended_customer do
    customer.suspended? && !customer.grace_period?
  end
end
```

## Pipeline position

Guards run right after `result`, before transactions:

```
trace > result > guard > transaction > rescue > callbacks > perform
```

Guard failures are caught by `result` (normal `error!` behavior). If a guard block itself raises, `rescue_from` still applies – the exception is converted to the mapped error before it leaves the guard layer, so it comes back as an `Err` just like an exception from `perform`. Callbacks don't fire when a guard fails – the operation was rejected, not attempted.

## DSL validation

`guard` validates all arguments at declaration time:

- **code** must be a Symbol
- **block** is required
- **`requires:`** must reference previously declared guard names (typos and forward references raise `ArgumentError`)
- Duplicate guard names within one class raise `ArgumentError`. A subclass may redeclare an inherited guard to override it – it keeps the parent's position, so its `requires:` can only name guards that run before that position
