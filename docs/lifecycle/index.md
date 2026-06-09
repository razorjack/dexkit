---
description: Dex::Lifecycle – state machines for ActiveRecord and Mongoid models with named transitions, on-record history, and dexkit-native tracing.
---

# Dex::Lifecycle

A state machine for ActiveRecord and Mongoid models that remembers who, when, and why. Current state lives on a column, history lives on a JSON array column on the same record, and transitions are named domain verbs.

## Quick start

```ruby
class Order::Lifecycle < Dex::Lifecycle
  description "Order lifecycle from creation to delivery"

  model Order
  history :transitions

  state :draft, initial: true
  state :pending
  state :confirmed
  state :shipped
  state :cancelled

  transition :submit,  from: :draft,                         to: :pending
  transition :confirm, from: :pending,                       to: :confirmed
  transition :ship,    from: :confirmed,                     to: :shipped
  transition :cancel,  from: [:draft, :pending, :confirmed], to: :cancelled

  guard :submit, :no_items, "Order must have at least one item" do
    record.line_items.empty?
  end

  before :confirm do
    record.confirmed_at = Time.current
  end

  after :cancel do
    Order::Refund.call!(order: record) if record.paid?
  end
end

class Order < ApplicationRecord
  include Order::Lifecycle.mixin
end
```

```ruby
order.lifecycle.submit!                # => "pending", persisted
order.lifecycle.submit                 # => Ok("pending") / Err(error)
order.lifecycle.can_submit?            # => true / false
order.lifecycle.available_transitions  # => [:submit, :cancel]
order.lifecycle.history                # => [HistoryEntry, ...]

Order.in_state(:pending)
Order.history_contains(via: "submit")
```

## Three pillars

**Field-first state.** The `state` column is the single source of truth. `order.state` is a column read, `Order.where(state: "pending")` is a plain query, and `insert_all` with pre-set states just works. No transition table, no joins.

**Native-array history.** When you declare `history :transitions`, every transition appends an entry to that column – state, transition name, UTC timestamp, optional metadata, and a [trace snapshot](/lifecycle/history#trace-snapshots) of the operation and actor that caused it. The audit trail lives on the row it describes.

**Named domain verbs.** `order.lifecycle.submit!` reads as a domain action. Two transitions into the same state stay distinct: `approve` and `auto_approve` can both land on `:approved` while carrying different guards and different history entries.

## Setup

Add the two columns (skip the history column if you don't declare `history`):

::: code-group

```ruby [PostgreSQL]
add_column :orders, :state, :string, default: "draft", null: false
add_column :orders, :transitions, :jsonb, default: []

add_index :orders, :state
add_index :orders, :transitions, using: :gin, opclass: :jsonb_path_ops
```

```ruby [MySQL]
add_column :orders, :state, :string, default: "draft", null: false
add_column :orders, :transitions, :json

add_index :orders, :state
```

```ruby [SQLite]
add_column :orders, :state, :string, default: "draft", null: false
add_column :orders, :transitions, :json, default: []

add_index :orders, :state
```

:::

The history column must be `jsonb` on PostgreSQL – plain `json` lacks the append and containment operators the lifecycle uses, and the mixin refuses to boot with a prescriptive error. The GIN index covers `history_contains` queries; skip it if you never query history.

On Mongoid there is no migration – the mixin installs `field :state` and `field :transitions` itself:

```ruby
class Order
  include Mongoid::Document
  include Order::Lifecycle.mixin

  index({ state: 1 })
end
```

## What you get

| | |
|---|---|
| [Declaration](/lifecycle/declaration) | `model`, `history`, `state`, `transition` – validated at load time |
| [Calling](/lifecycle/calling) | `submit!`, `submit` (Ok/Err), `can_submit?`, `available_transitions` |
| [Guards](/lifecycle/guards) | Inline preconditions with the same threat convention as Operation |
| [Callbacks](/lifecycle/callbacks) | `before` / `after` / `:any`, with `after` deferred to commit |
| [History](/lifecycle/history) | Self-contained audit entries with trace snapshots |
| [Staging](/lifecycle/staging) | Apply a transition in memory, persist with the next save |
| [Scopes](/lifecycle/scopes) | `in_state`, `not_in_state`, `history_contains` on every backend |
| [Set-based transitions](/lifecycle/primitives) | `update_attrs_for` – bulk moves that keep the audit trail |
| [Testing](/lifecycle/testing) | `assert_transition`, `assert_history_includes`, and friends |

## When to reach for it

Records that march through states and someone eventually asks "who moved this and why": orders, payments, leave requests, fulfillment, moderation queues. It shines in dexkit apps – an Operation that calls `order.lifecycle.submit!` records itself in the history entry with zero wiring (see [Operations That Transition](/lifecycle/recipes/operations-that-transition)).

It is not the only good answer. If you need an immutable, append-only audit table for a regulated domain, or your team runs deep statesman tooling already, see [vs Statesman & AASM](/lifecycle/comparison) for an honest take on the trade-offs.
