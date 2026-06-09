---
description: Bulk lifecycle transitions – a project wrapper around update_attrs_for and update_all with from-state scoping and counters.
---

# Bulk Update

[`update_attrs_for`](/lifecycle/primitives) deliberately stops at building the attributes – your code owns the scope and the `update_all` call. Once you have more than a couple of bulk paths, wrap the convention once:

```ruby
# app/lib/bulk_transition.rb
module BulkTransition
  # Moves every record in `scope` through `transition_name` in one UPDATE,
  # appending the canonical history entry per row. The scope is narrowed to
  # the transition's declared from-states, mirroring the single-record check.
  def self.call(scope, transition_name, meta: {})
    lifecycle = scope.klass.dex_lifecycle_class
    transition = lifecycle.find_transition(transition_name) or
      raise ArgumentError, "unknown transition :#{transition_name}"

    from_states = transition.from.map(&:to_s)
    affected = scope.in_state(*from_states).update_all(
      lifecycle.update_attrs_for(transition_name, meta: meta)
    )

    Rails.logger.info(
      "[bulk_transition] #{scope.klass.name} :#{transition_name} " \
        "moved #{affected} row(s)"
    )
    affected
  end
end
```

```ruby
# nightly job: cancel stale drafts
BulkTransition.call(
  Order.where(created_at: ..30.days.ago),
  :cancel,
  meta: { reason: "stale draft sweep" }
)
```

What the wrapper adds over the raw primitive:

- **From-state scoping.** `in_state(*transition.from)` mirrors the single-record from-check, so the sweep can't move rows that the transition wouldn't accept.
- **A counter you can assert on and log.**

What it still doesn't do – by design, the same trade-offs as the primitive: no guards (rows are never loaded), no callbacks, no validations, no optimistic locking. If a bulk path needs guard evaluation, it isn't a bulk path – iterate with `find_each` and call `lifecycle.cancel!` per record, and accept the row-by-row cost.

Fork this to fit your app: add instrumentation, batch in `in_batches` for very large scopes, or publish a summary event after the sweep.
