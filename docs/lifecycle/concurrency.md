---
description: Dex::Lifecycle concurrency – opt-in optimistic locking via lock_version, ConcurrentTransition errors, and the risks without locking.
---

# Concurrency

Lifecycle leans on Rails-default concurrency primitives instead of inventing its own. If the model has a `lock_version` column, you're protected; if not, concurrent transitions on the same record race. Most apps never see two processes transitioning the same record in the same instant – but know which side of that line you're on.

## Optimistic locking (ActiveRecord)

Add the standard column and ActiveRecord does the rest – every UPDATE carries `WHERE lock_version = N`:

```ruby
add_column :orders, :lock_version, :integer, default: 0, null: false
```

When a concurrent write wins, `save!` raises `ActiveRecord::StaleObjectError`, which the lifecycle re-raises as a typed, safe-mode-friendly error:

```ruby
order.lifecycle.confirm!
# Dex::Lifecycle::ConcurrentTransition (code :concurrent_transition):
#   Order::Lifecycle could not transition Order#42 via :confirm -- the
#   record was modified concurrently. Reload and retry.
```

`ConcurrentTransition` inherits from `Dex::Error`, so the safe form returns it as an `Err` you can pattern match on. The retry is yours:

```ruby
begin
  order.lifecycle.confirm!
rescue Dex::Lifecycle::ConcurrentTransition
  order.reload
  retry if order.lifecycle.can_confirm?
end
```

Pessimistic locking works too, entirely outside the lifecycle: `Order.lock.find(id)` before transitioning serializes writers on the row.

## Mongoid

Mongoid has no `lock_version`. The natural primitive is a compare-and-swap through `find_one_and_update` with a state predicate – small enough that it ships as a copy-in recipe rather than a feature: [Mongoid CAS](/lifecycle/recipes/mongoid-cas).

## What happens without locking

Two processes load the same `draft` order and both call `submit!`:

- Both pass the from-state check (each sees `draft` in memory).
- Both saves succeed; last write wins on the state column.
- **History appends can vanish.** Each process read the pre-update array, appended its entry in memory, and wrote the whole array back – the second write clobbers the first's entry. (Mongoid's `$push` is atomic per document, so set-based appends are safe there, but the state column still races.)

The same applies to overlapping [set-based updates](/lifecycle/primitives): `update_all` never consults `lock_version`, so partition your scopes (`where(state: "draft")` makes overlapping jobs idempotent-ish but entries can still interleave) or serialize the workers.

If concurrent transitions on one record are a real scenario in your domain, add `lock_version` – it's one column.
