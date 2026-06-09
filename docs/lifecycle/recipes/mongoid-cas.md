---
description: Compare-and-swap lifecycle transitions on Mongoid – find_one_and_update with a state predicate for concurrent writers.
---

# Mongoid CAS

Mongoid has no `lock_version`, so [optimistic locking](/lifecycle/concurrency) doesn't apply. MongoDB's native answer is a compare-and-swap: one `find_one_and_update` whose filter includes the expected state. If a concurrent writer got there first, the filter matches nothing and you know immediately.

```ruby
# app/lib/cas_transition.rb
module CasTransition
  # Atomically applies `transition_name` to `record` -- the state predicate
  # in the filter guarantees no concurrent writer raced us. Returns the new
  # state, or raises ConcurrentTransition.
  def self.call!(record, transition_name, meta: {})
    lifecycle = record.class.dex_lifecycle_class
    transition = lifecycle.find_transition(transition_name) or
      raise ArgumentError, "unknown transition :#{transition_name}"

    attrs = lifecycle.update_attrs_for(transition_name, meta: meta)
    result = record.class.collection.find_one_and_update(
      {
        "_id" => record.id,
        lifecycle.state_column.to_s => { "$in" => transition.from.map(&:to_s) }
      },
      attrs,
      return_document: :after
    )

    if result.nil?
      raise Dex::Lifecycle::ConcurrentTransition,
        "#{lifecycle.name} could not transition " \
          "#{record.class.name}##{record.id} via :#{transition_name} -- " \
          "the record was modified concurrently. Reload and retry."
    end

    record.reload
    result[lifecycle.state_column.to_s]
  end
end
```

```ruby
CasTransition.call!(order, :confirm, meta: { agent_id: 7 })
# => "confirmed", or raises Dex::Lifecycle::ConcurrentTransition
```

The pieces the lifecycle provides: `update_attrs_for` builds the `$set`/`$push` document with the canonical history entry (timestamp, meta, trace snapshot), and `ConcurrentTransition` keeps the error contract identical to the ActiveRecord locking path – callers rescue one class either way.

What this trades away: guards and callbacks don't run (the document is updated server-side), and validations are bypassed. For most CAS use cases – a worker pool competing over a queue of records – that's exactly right: the state predicate *is* the guard. If you need the full pipeline and CAS semantics, run the CAS first to claim the record, then do the work:

```ruby
CasTransition.call!(order, :claim)        # only one worker wins
order.lifecycle.process!(meta: { worker: hostname })  # full pipeline
```
