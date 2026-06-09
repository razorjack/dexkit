---
description: Dex::Lifecycle callbacks – before and after hooks per transition or for :any, with after deferred until the database commit.
---

# Callbacks

Two callback timings, scoped to a transition or to `:any`:

```ruby
class Order::Lifecycle < Dex::Lifecycle
  model Order
  history :transitions

  state :pending, initial: true
  state :confirmed
  state :cancelled

  transition :confirm, from: :pending,               to: :confirmed
  transition :cancel,  from: [:pending, :confirmed], to: :cancelled

  before :confirm do
    record.confirmed_at = Time.current
  end

  after :confirm do
    OrderMailer.confirmed(record).deliver_later
  end

  after :any do
    Metrics.increment("orders.transition", tags: { via: via, to: to })
  end
end
```

## `before`

Runs after guards pass, before the save. The block can modify the record – changes persist in the same UPDATE as the state change. Raising aborts the transition; nothing is persisted.

## `after`

Runs after the transition is durably persisted: from `after_commit` on ActiveRecord, `after_save` on Mongoid (where dexkit doesn't manage transactions). That makes `after` safe for irreversible side effects – emails, API calls, job enqueues – because a wrapping transaction that rolls back means the callback never fires:

```ruby
Order.transaction do
  order.lifecycle.confirm!
  raise ActiveRecord::Rollback
end
# state unchanged in the database, after :confirm never ran
```

The flip side: raising in an `after` callback propagates to the caller but does **not** roll back the state change – it's already committed. If you need atomicity between the state change and a side effect, do the side effect in `before` so it joins the transaction, or make it retryable.

Multiple callbacks of the same timing run in declaration order, parent lifecycle first, with `:any` callbacks after transition-specific ones.

## The callback context

Both timings run on a context carrying the transition's data:

| Method | Value |
|---|---|
| `record` | the model instance |
| `meta` | the `meta:` hash passed to the call |
| `from` / `to` | states as strings, captured when the transition applied |
| `via` | transition name (symbol) |
| `trace` | the [trace snapshot](/lifecycle/history#trace-snapshots), or `nil` |

For [staged transitions](/lifecycle/staging), `from`, `to`, and `trace` are captured at stage time – each flushed callback sees its own transition's data, even when several staged transitions flush in one commit. One consequence of deferred flushing: by the time `after :submit` fires, `record.state` may already be a later state. Use `to` rather than `record.state` inside `after` blocks.

## Testing note

Because `after` callbacks ride `after_commit`, they don't fire inside transactional test fixtures – the test transaction never commits. See [Testing](/lifecycle/testing#after-callbacks-and-transactional-fixtures) for the options.

There is no `around` callback and no failure callback (`after_failure`) in this release.
