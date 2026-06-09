---
description: Dex::Lifecycle compared with statesman and AASM – storage models, history, staging, and when each library is the right choice.
---

# vs Statesman & AASM

Ruby already has excellent state-machine libraries. Statesman and AASM are mature, battle-tested, and well-designed for the constraints they chose. Dex::Lifecycle doesn't try to out-feature them – it extends the dexkit mental model (guards, `Ok`/`Err`, tracing, testing, export) to state transitions. If you're not on dexkit, they're probably the better pick.

## The short version

| | AASM | Statesman | Dex::Lifecycle |
|---|---|---|---|
| State storage | column | column (+ transition table) | column |
| History | – | separate transition table | JSON array on the record |
| History immutability | – | append-only by design | mutable (it's a column) |
| Bulk transitions with history | – | – | `update_attrs_for` + `update_all` |
| Stage with other edits in one save | – | – | `stage.submit` |
| Guards | yes | yes | yes, threat convention + error codes |
| Result objects | boolean / bang | boolean / bang | `Ok`/`Err` + bang |
| Who/why in history | – | metadata column | meta + automatic trace snapshot |
| Backends | AR, Mongoid | AR (Mongoid retired) | PostgreSQL, MySQL, SQLite, Mongoid |

## When statesman wins

Statesman stores every transition as a row in a dedicated table. That is the right architecture when the audit trail itself is the product: regulated domains, financial state, anywhere "the history cannot be silently rewritten" is a requirement rather than a preference. An append-only table with foreign keys is simply a stronger guarantee than a JSON column, and statesman's operational tooling around it has years of production hardening. If that's your constraint, use statesman – it's an excellent library.

## When AASM wins

AASM is the simplest path to a column-backed state machine with events and guards, no history, minimal ceremony. A small app that needs `aasm column: :state` and three events doesn't need anything dexkit ships.

## When Dex::Lifecycle wins

- **You're on dexkit.** Transitions share the toolkit's vocabulary: the same guard convention as Operation, the same `Ok`/`Err`, the same test helper style. An Operation that calls `order.lifecycle.submit!` lands in the history entry automatically, with the actor and trace – that integration is the actual pitch, not the storage model.
- **You want history without a second table.** One record, one row, self-contained audit entries – `insert_all` friendly, no joins, portable across four backends.
- **You stage transitions with other edits.** `order.lifecycle.stage.submit` + `save!` persists a transition and a form update in one UPDATE.
- **You move records in bulk and refuse to lose the trail.** `update_attrs_for` appends a proper history entry to ten thousand rows in one statement.

## The same lifecycle, three ways

```ruby
# AASM
class Order < ApplicationRecord
  include AASM

  aasm column: :state do
    state :draft, initial: true
    state :pending

    event :submit do
      transitions from: :draft, to: :pending,
        guard: -> { line_items.any? }
    end
  end
end

order.submit!   # methods live on the model
```

```ruby
# Statesman
class OrderStateMachine
  include Statesman::Machine

  state :draft, initial: true
  state :pending

  transition from: :draft, to: :pending

  guard_transition(to: :pending) { |order| order.line_items.any? }
end

# + OrderTransition model, migration, and Statesman::Adapters glue
order.state_machine.transition_to!(:pending)
```

```ruby
# Dex::Lifecycle
class Order::Lifecycle < Dex::Lifecycle
  model Order
  history :transitions

  state :draft, initial: true
  state :pending

  transition :submit, from: :draft, to: :pending

  guard :submit, :no_items, "Order must have at least one item" do
    record.line_items.empty?
  end
end

order.lifecycle.submit!   # named verb, history entry, trace snapshot
```

Note the differences the table can't show: statesman transitions to a *state* while Lifecycle invokes a named *verb* (`approve` and `auto_approve` can both land on `:approved` as distinct facts), and the Lifecycle guard failure comes back as `Err(code: :no_items)` with a prescriptive message rather than a boolean.

One honest caveat to close on: dexkit-style tracing is not magic that only Lifecycle can have – you can wrap statesman or AASM with `Dex::Trace` yourself. Lifecycle just does it out of the box.
