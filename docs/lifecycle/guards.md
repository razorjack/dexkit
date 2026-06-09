---
description: Dex::Lifecycle guards – inline transition preconditions using the same threat-detecting convention as Dex::Operation.
---

# Guards

Guards are inline preconditions scoped to a transition. They use the same threat-detecting convention as [Operation guards](/operation/guards): **a truthy block means the threat is real and the transition is blocked.** The guard's code becomes the error code.

```ruby
class Order::Lifecycle < Dex::Lifecycle
  model Order
  state :draft, initial: true
  state :pending
  transition :submit, from: :draft, to: :pending

  guard :submit, :no_items, "Order must have at least one item" do
    record.line_items.empty?
  end

  guard :submit, :over_limit, "Order exceeds the credit limit" do
    record.total > record.customer.credit_limit
  end
end
```

```ruby
order.lifecycle.submit!
# Dex::Error (code :no_items):
#   Order::Lifecycle cannot transition Order#42 via :submit -- guard
#   :no_items failed: "Order must have at least one item".
```

The error's backtrace leads with the guard block's source location, so a failure in production logs points at the exact line that declared the condition.

## The guard context

Blocks are evaluated on a context exposing the transition's coordinates:

```ruby
guard :cancel, :already_shipped, "Shipped orders cannot be cancelled" do
  record.shipments.any? && from == "confirmed"
end
```

| Method | Value |
|---|---|
| `record` | the model instance |
| `from` | current state (string) |
| `to` | target state (string) |
| `via` | transition name (symbol) |

Guards do not receive `meta` – they answer "is this transition possible right now?", which is exactly what `can_submit?` asks without arguments.

## Evaluation order

Multiple guards on a transition run in declaration order; the first truthy one raises and the rest never run. Guards inherited from a parent lifecycle run before the child's. The same code on different transitions is fine; a duplicate code on the same transition (including across inheritance) raises at declaration.

## Guards and read paths

`can_submit?` and `available_transitions` evaluate the same guard blocks without raising:

```ruby
order.lifecycle.can_submit?           # => false when any guard trips
order.lifecycle.available_transitions # only transitions whose guards pass
```

Guard blocks should be cheap and side-effect free – they run on every `can_` check, so a guard that fires off queries gets multiplied by however many records you render.

## Lifecycle guards vs Operation guards

Both exist, and they answer different questions. Operation guards check business preconditions of the use case ("is this user allowed to submit?"); lifecycle guards check state preconditions of the record ("does this order have items?"). When an Operation drives the transition, put each rule where someone debugging it would look first:

```ruby
class Order::Submit < Dex::Operation
  prop :order, _Ref(Order)

  guard :unauthorized, "Not allowed to submit orders" do
    !Dex.context[:current_user].can_submit_orders?
  end

  def perform
    order.lifecycle.submit!   # :no_items guard lives on the lifecycle
    order
  end
end
```
