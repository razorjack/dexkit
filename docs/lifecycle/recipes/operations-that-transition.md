---
description: Dex::Operation + Dex::Lifecycle – operations that transition records, with the operation and actor recorded in history automatically.
---

# Operations That Transition

This is the composition Lifecycle was built for. An Operation does the work of a use case; the lifecycle owns the state change inside it. Because both share `Dex::Trace`, the history entry records *which operation* moved the record and *who ran it* – with zero wiring.

```ruby
class Order::Submit < Dex::Operation
  prop :order, _Ref(Order)

  guard :unauthorized, "Not allowed to submit orders" do
    !Dex.context[:current_user]&.can_submit_orders?
  end

  transaction true

  def perform
    order.update!(submitted_at: Time.current)
    order.lifecycle.submit!(meta: { source: "checkout" })
    order
  end
end
```

```ruby
Dex::Trace.start(actor: { type: "user", id: current_user.id }) do
  Order::Submit.call!(order: order)
end

order.lifecycle.history.last.trace
# => [{ "type" => "actor", "actor_type" => "user", "id" => "42" },
#     { "type" => "operation", "class" => "Order::Submit",
#       "id" => "op_8f3kd02m" }]
```

Six months later, "why is this order pending?" is answered by the row itself: submitted via `Order::Submit`, by user 42, at this timestamp, from checkout. No log archaeology.

## Where each rule lives

Both layers have guards; put each rule where someone debugging would look first:

- **Operation guards** check the use case: permissions, feature flags, rate limits. They concern *this invocation*.
- **Lifecycle guards** check the record: does the order have items, is the address present. They concern *the state change* – and they protect every path to it, including console sessions and other operations.

## Transactions and `after` callbacks compose correctly

With `transaction true`, the operation wraps `perform` in a transaction. The lifecycle's `after` callbacks ride `after_commit`, so they fire only when the operation's transaction actually commits – an operation that raises after the transition leaves no state change and fires no side effects:

```ruby
def perform
  order.lifecycle.submit!
  charge_payment!     # raises -> transaction rolls back ->
  order               # state unchanged, after :submit never fires
end
```

## Events, if you publish them

There is no automatic event publication. When a transition should announce itself, publish from an `after` callback – it fires post-commit, so subscribers never see a state that later rolled back:

```ruby
after :submit do
  Order::Submitted.publish(order_id: record.id, meta: meta)
end
```
