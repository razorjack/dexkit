---
description: Dex::Lifecycle update_attrs_for – the set-based transition primitive that moves many rows in one UPDATE while keeping the audit trail.
---

# Set-Based Transitions

Moving ten thousand rows through a transition one `save!` at a time is not a plan. `update_attrs_for` is the primitive for the set-based path: it returns an adapter-appropriate attributes hash that you feed to `update_all`, moving every row **and appending the canonical history entry to each** in a single statement.

```ruby
Order.where(state: "draft", created_at: ..30.days.ago).update_all(
  Order::Lifecycle.update_attrs_for(:cancel, meta: { reason: "stale" })
)
# one UPDATE; every row gets state="cancelled" and a history entry
```

The generated attributes per backend:

```ruby
# PostgreSQL
{ state: "cancelled",
  transitions: Arel.sql("COALESCE(transitions, '[]'::jsonb) || '[...]'::jsonb") }

# MySQL
{ state: "cancelled",
  transitions: Arel.sql("JSON_ARRAY_APPEND(COALESCE(transitions, " \
                        "JSON_ARRAY()), '$', CAST('...' AS JSON))") }

# SQLite
{ state: "cancelled",
  transitions: Arel.sql("json_insert(COALESCE(transitions, '[]'), " \
                        "'$[#]', json('...'))") }

# Mongoid
{ "$set" => { "state" => "cancelled" },
  "$push" => { "transitions" => { "state" => "cancelled", ... } } }
```

## The division of labor

The primitive owns the hard parts – the canonical entry schema (timestamp, meta, [trace snapshot](/lifecycle/history#trace-snapshots) when active) and the adapter-specific JSON append. Everything else is deliberately yours, visible at the call site:

What it does **not** do:

- **No guards** – rows are never loaded into memory.
- **No callbacks** – neither `before` nor `after` fire.
- **No from-state enforcement** – your `where` clause is the from-state check. `Order.where(state: "draft")` *is* the guard here; forget it and you'll move rows that shouldn't move.
- **No model validations.**
- **No optimistic locking** – `update_all` never bumps `lock_version`. See [Concurrency](/lifecycle/concurrency).

If you reach for this primitive more than a couple of times, wrap it in a project-specific helper – the [Bulk Update recipe](/lifecycle/recipes/bulk-update) shows a worked version with scope conventions and counters.

## Ad-hoc moves

For a set-based move that isn't a declared transition – a data migration, an operational fix – pass an undeclared name and an explicit target:

```ruby
Order.where(state: "confirmed", flagged: true).update_all(
  Order::Lifecycle.update_attrs_for(:compliance_hold, to: :pending)
)
```

The target must be a declared state, and the passed name is recorded as `via` in each entry, so the audit trail says exactly what happened. Passing `to:` together with a declared transition name raises – a declared transition's target is not overridable.
