# Dex::Lifecycle – LLM Reference

Compact reference for AI coding agents. Full docs: https://dex.razorjack.net/lifecycle/ · Source: https://github.com/razorjack/dexkit

Install with `rake dex:guides` or copy manually to `app/lifecycles/AGENTS.md`.

---

## Reference Lifecycle

All examples below build on this lifecycle unless noted otherwise:

```ruby
class Order::Lifecycle < Dex::Lifecycle
  description "Order lifecycle from creation to delivery"

  model Order
  history :transitions

  state :draft, initial: true
  state :pending
  state :confirmed
  state :shipped
  state :delivered
  state :cancelled

  transition :submit, from: :draft, to: :pending
  transition :confirm, from: :pending, to: :confirmed
  transition :ship, from: :confirmed, to: :shipped
  transition :deliver, from: :shipped, to: :delivered
  transition :cancel, from: [:draft, :pending, :confirmed], to: :cancelled

  guard :submit, :no_items, "Order must have at least one item" do
    record.items.empty?
  end

  before :confirm do
    record.confirmed_at = Time.current
  end

  after :cancel do
    Payments::Refund.call(order: record) if record.paid?
  end
end

class Order < ApplicationRecord
  include Order::Lifecycle.mixin
end
```

---

## Core Concepts

**Field-first state.** The `state` column on the model is the source of truth. `order.state` is a field read. `Order.where(state: "pending")` works on every backend.

**Native-array history.** A JSON/array column on the same record stores the full transition history. No separate table.

**Named domain verbs.** Transitions have names (`submit`, `confirm`, `ship`) that read as domain actions.

**Adapters.** PostgreSQL (`jsonb`), MySQL (`json`), SQLite (`json`), Mongoid (`Array`). Same DSL, same API. Backend is detected at mixin-include time.

---

## DSL

### `model`

```ruby
model Order                    # state column defaults to :state
model Order, column: :status   # custom state column
```

Required. One per class. Class must be `ActiveRecord::Base` subclass or include `Mongoid::Document`. The mixin must be included into the declared model (or a subclass of it) – a mismatch raises. A model has exactly one lifecycle; including a second raises. A model that already defines `#lifecycle` raises.

### `history`

```ruby
history :transitions                        # log transitions (default)
history :transitions, seed_initial: true    # also write a seed entry on create
```

Optional. When omitted, no history is tracked.

### `state`

```ruby
state :draft, initial: true
state :pending
state :cancelled
```

Exactly one `initial: true` state. Symbols only. Duplicates raise at declaration.

### `transition`

```ruby
transition :submit, from: :draft, to: :pending
transition :cancel, from: [:draft, :pending], to: :cancelled
transition :reopen, from: :cancelled, to: :draft     # back-transitions OK
```

`from:` accepts a symbol or array. `to:` is a single symbol. Both must reference declared states.

Transition names must be unique, must not end in `!`/`?`, and must not collide with any method on the lifecycle accessor – **including Object/Kernel methods** (`tap`, `then`, `freeze`, `send`, ...), because the safe form `record.lifecycle.tap` would dispatch to `Kernel#tap`, never the transition. All checked at declaration time.

### `guard`

```ruby
guard :submit, :no_items, "Order must have at least one item" do
  record.items.empty?
end
```

Threat-detecting convention: **truthy block = threat detected = guard fires (transition blocked).** Guard name is the error code. Block `instance_exec`'d on a context exposing `record`, `from`, `to`, `via`. Guards do not receive `meta`.

Multiple guards per transition; evaluated in declaration order. Same code across different transitions is fine; duplicate code on one transition (incl. across inheritance) raises. Guard failure backtraces lead with the guard block's `source_location`.

### `before` / `after`

```ruby
before :submit do
  record.submitted_at = Time.current
end

after :confirm do
  Warehouse::Reserve.call(order: record)
end

after :any do
  AuditLog.record!(record, state: record.state)
end
```

**`before`** runs after guards pass, before the save. Can modify the record; changes are saved with the state change. Raising aborts the transition.

**`after`** runs after successful persistence (`after_commit` on AR, `after_save` on Mongoid). Safe for irreversible side effects. Raising does **not** roll back the state change.

`:any` matches every transition.

---

## Call Site

All transition methods go through `record.lifecycle`:

```ruby
order.lifecycle.submit!                       # raises Dex::Error on failure; returns new state string
order.lifecycle.submit                        # returns Dex::Ok(state) / Dex::Err(error)
order.lifecycle.submit!(meta: { source: "api" })  # meta stored in history entry

order.lifecycle.can_submit?            # state + guards check; no side effects
order.lifecycle.available_transitions  # transitions reachable from current state (that pass guards)

order.lifecycle.history                # [HistoryEntry, ...]
order.lifecycle.last_entry_for(:pending)  # most recent entry with state == "pending"
order.lifecycle.in_state?(:pending, :confirmed)
```

### Safe mode

```ruby
case order.lifecycle.submit(meta: { source: "api" })
in Dex::Ok[state]
  redirect_to order, notice: "Order submitted"
in Dex::Err(code: :no_items)
  redirect_to order, alert: "Cannot submit – no items"
in Dex::Err[error]
  redirect_to order, alert: error.message
end
```

`submit` catches `Dex::Error` only. Other exceptions (ActiveRecord, RuntimeError) propagate.

**The save is a real save.** Transitions persist via `record.save!`: the full validation set runs (an unrelated invalid attribute raises `ActiveRecord::RecordInvalid` – from the safe form too), all dirty attributes persist together, and a failed save leaves the transition applied in memory (dirty columns + pending after callbacks; fix and re-save to complete, or `reload` to discard).

`meta:` is the only accepted keyword and must be a Hash – `submit!(metta: ...)`, positional args, and `meta: "x"` raise `ArgumentError`.

---

## Staging

Apply a transition in memory; save later.

```ruby
post.lifecycle.stage.submit!(meta: { source: "api" })
post.lifecycle.staged?                # => true
post.lifecycle.staged_transitions     # => [:submit]

post.save!                            # flush happens here; after callbacks fire

# Or revert:
post.lifecycle.unstage!
```

Chained stages before save:

```ruby
post = Post.new
post.lifecycle.stage.submit
post.lifecycle.stage.confirm
post.save!
# => one INSERT with state="confirmed", history with both entries
# => after_submit fires, then after_confirm, on commit
```

Guards + `before` callbacks run **at stage time**. `after` callbacks run **on commit**. Trace frames are snapshotted at stage time. `unstage!` restores only the state/history columns – attribute changes made by `before` callbacks survive. There is no `stage.can_x?` (raises a prescriptive `NoMethodError` – use `record.lifecycle.can_x?`).

---

## Model Mixin

```ruby
class Order < ApplicationRecord
  include Order::Lifecycle.mixin
end
```

Adds:

- `lifecycle` instance method
- Validation: `state` must be one of the declared states
- Scopes: `Order.in_state(:pending)`, `Order.not_in_state(:cancelled)`, `Order.history_contains(...)`
- Default state on `Order.new`
- Flush hooks (`after_commit` on AR; `after_save` on Mongoid)
- `reload` override to reset staged list

Calling `.mixin` finalizes the lifecycle class and detects the backend.

---

## Scopes

```ruby
Order.in_state(:pending)
Order.in_state(:shipped, :delivered)
Order.not_in_state(:cancelled)

Order.history_contains(state: "pending")
Order.history_contains(via: "submit")
Order.history_contains(state: "cancelled", meta: { agent_id: 7 })
Order.in_state(:pending).history_contains(via: "submit")
```

Per-backend query shape:

- **PostgreSQL**: `WHERE transitions @> '[{"state":"pending"}]'::jsonb`
- **MySQL**: `WHERE JSON_CONTAINS(transitions, '{"state":"pending"}', '$')`
- **SQLite**: `WHERE EXISTS (SELECT 1 FROM json_each(transitions) WHERE json_extract(value, '$.state') = 'pending')`
- **Mongoid**: `where(transitions: { "$elemMatch" => { "state" => "pending" } })`

---

## History

```ruby
order.lifecycle.history
# => [
#   #<HistoryEntry state="pending" via="submit" at=2026-03-30 10:05:00 UTC meta={"source"=>"web"} trace=[...]>
# ]
```

Per-entry fields:

- `state` – state after this entry
- `via` – transition name (nil for seed entry)
- `at` – `Time` in UTC, microsecond precision
- `meta` – hash with **string keys all the way down**; symbol values become strings on write
- `trace` – snapshot of `Dex::Trace.current` if active (string-keyed hashes); nil otherwise

Entries are string-keyed at write time, so reads before save match reads after a JSON round-trip.

---

## Trace Integration

When called from inside an Operation, transitions automatically record the operation in the history entry:

```ruby
class Orders::Submit < Dex::Operation
  prop :order, _Ref(Order)

  def perform
    order.lifecycle.submit!
    order
  end
end

Dex::Trace.start(actor: { type: "user", id: "42" }) do
  Orders::Submit.call!(order: order)
end

order.lifecycle.history.last.trace
# => [{ "type" => "actor", "actor_type" => "user", "id" => "42" },
#     { "type" => "operation", "class" => "Orders::Submit",
#       "id" => "op_..." }]
```

---

## Introspection & Export

```ruby
Order::Lifecycle.states            # [:draft, :pending, :confirmed, ...]
Order::Lifecycle.initial_state     # :draft
Order::Lifecycle.transitions       # [TransitionDef(:submit, ...), ...]
Order::Lifecycle.model_class       # Order
Order::Lifecycle.state_column      # :state
Order::Lifecycle.history_column    # :transitions

Order::Lifecycle.contract          # Contract(states:, initial_state:, transitions:, guards:)
Order::Lifecycle.to_h              # Hash for serialization / logging
Order::Lifecycle.to_json_schema    # JSON Schema (draft 2020-12)

Dex::Lifecycle.export(format: :hash)         # all registered lifecycles
Dex::Lifecycle.export(format: :json_schema)
```

`to_json_schema` describes the record's lifecycle-managed fields: `properties` keyed by the actual column names (state column as a string enum; history column as an array of entry objects), `required: [state_column]`, plus the machine definition (transitions with guards) under the custom `lifecycle` keyword.

```ruby
```

---

## `update_all` primitive

For set-based transitions – moving many rows in a single SQL statement – `update_attrs_for` returns an adapter-appropriate hash to feed to `update_all`:

```ruby
Order.where(state: "draft", auto_approve: true).update_all(
  Order::Lifecycle.update_attrs_for(:submit, meta: { reason: "auto_approved" })
)
# => one UPDATE, one history append per row
```

Bypasses guards, callbacks, and validations. Caller owns scope choice and concurrency. Also accepts `to:` (Symbol, declared state) for ad-hoc moves with an undeclared name – the passed name is recorded as `via`. Passing `to:` with a declared transition name raises (the target is not overridable). Requires the mixin to be installed first (backend binding).

---

## Concurrency

**ActiveRecord optimistic locking.** If the model has a `lock_version:integer` column, the lifecycle catches `ActiveRecord::StaleObjectError` on `save!` and re-raises as `Dex::Lifecycle::ConcurrentTransition` with `code: :concurrent_transition`. No DSL knob; the column is the opt-in.

**Mongoid CAS.** No built-in support. Ships as a recipe (`find_one_and_update` with a state predicate).

**`update_all` is never lock-protected** – AR does not bump `lock_version` there. Partition scopes or serialize workers if order matters.

---

## Testing

```ruby
class Order::LifecycleTest < ActiveSupport::TestCase
  include Dex::Lifecycle::TestHelpers  # or include Dex::TestHelpers

  def setup
    @order = Order.create!(state: "draft")
  end

  def test_submit
    assert_transition @order, :submit, to: "pending"
  end

  def test_submit_blocked_without_items
    assert_transition_fails @order, :submit, code: :no_items
  end

  def test_cancel_available_from_many_states
    %w[draft pending confirmed].each do |state|
      order = Order.create!(state: state)
      assert_can_transition order, :cancel
    end
  end

  def test_history_captures_trace
    Dex::Trace.start(actor: { type: "user", id: "42" }) do
      @order.lifecycle.submit!
    end
    assert_history_includes @order, state: "pending", via: "submit"
  end

  def test_staging
    @order.lifecycle.stage.submit
    assert_staged @order, :submit
    @order.save!
    refute_staged @order
  end
end
```

Available assertions: `assert_transition`, `assert_transition_fails`, `assert_can_transition`, `refute_can_transition`, `assert_in_state`, `assert_history_includes`, `assert_staged`, `refute_staged`.

---

## Schema Setup

**PostgreSQL / MySQL / SQLite (AR):**

```ruby
add_column :orders, :state, :string, default: "draft", null: false
add_column :orders, :transitions, :jsonb, default: []   # PG; :json on MySQL/SQLite

add_index :orders, :state
add_index :orders, :transitions, using: :gin, opclass: :jsonb_path_ops  # PG only
```

On PostgreSQL the history column **must be `jsonb`** (plain `json` lacks the `||`/`@>` operators – rejected at mixin time). A `serialize` declaration on the history column is rejected on every adapter (double encoding). The mixin installs a model-level attribute default for the state column, so `Order.new` carries the initial state even without a DB default. Schema checks run when the mixin is included, so the model class needs a connected, migrated database at load time.

**Mongoid:** no migration. The mixin installs `field :state` and `field :transitions` automatically.

---

## Common Patterns

### Operation that transitions

```ruby
class Orders::Submit < Dex::Operation
  prop :order, _Ref(Order)

  guard :unauthorized, "Not allowed" do
    !Dex.context[:current_user].can_submit?(order)
  end

  transaction true

  def perform
    order.lifecycle.submit!
    order
  end
end
```

### Controller with safe mode

```ruby
def confirm
  case @order.lifecycle.confirm(meta: { by: current_user.id })
  in Dex::Ok[_]
    redirect_to @order, notice: "Confirmed"
  in Dex::Err[error]
    redirect_to @order, alert: error.message
  end
end
```

### Building a record with initial transitions

```ruby
post = Post.new(title: "Hello")
post.lifecycle.stage.submit
post.lifecycle.stage.confirm
post.save!
# => one INSERT with state="confirmed" and two history entries
```

---

## Out of scope for v1

- Automatic transaction wrapping (use explicit `ActiveRecord::Base.transaction { ... }`)
- `around` callbacks
- `after_failure` / failure callbacks
- Auto-event publication from transitions (publish inside an `after` callback)
- Async transitions
- Set-based transition DSL (use `update_attrs_for` + `update_all`)
- `remove_state` / `remove_transition` for template inheritance
- State constants (`Order::Lifecycle::PENDING`)
