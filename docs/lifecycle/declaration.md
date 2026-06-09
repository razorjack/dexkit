---
description: Dex::Lifecycle declaration DSL – model, history, state, and transition, validated at load time with prescriptive errors.
---

# Declaring a Lifecycle

A lifecycle is a class. States, transitions, guards, and callbacks are declared at the class level and validated mechanically – an invalid declaration raises `ArgumentError` the moment the class loads or finalizes, not at the first runtime call.

```ruby
class Order::Lifecycle < Dex::Lifecycle
  description "Order lifecycle from creation to delivery"

  model Order
  history :transitions

  state :draft, initial: true
  state :pending
  state :cancelled

  transition :submit, from: :draft,             to: :pending
  transition :cancel, from: [:draft, :pending], to: :cancelled
end
```

## `model`

```ruby
model Order                    # state column defaults to :state
model Order, column: :status   # custom state column
```

Required, once per class. The class must be an `ActiveRecord::Base` subclass or include `Mongoid::Document`. Declaring `model` twice raises; so does `model(column: :status)` without the class.

## `history`

```ruby
history :transitions                       # log transitions (default)
history :transitions, seed_initial: true   # also write an entry on create
```

Optional, once per class. When omitted, no history is tracked. With `seed_initial: true`, record creation writes a seed entry for the initial state (`via` is `nil`), so the first thing in every history is the record's birth. The default is `false`: a record born in `:draft` has no entry for `:draft` because no transition produced it.

Column requirements per backend – checked when the mixin is included, with the migration snippet in the error message:

| Backend | Column type |
|---|---|
| PostgreSQL | `jsonb` (plain `json` is rejected – it lacks `\|\|` and `@>`) |
| MySQL | `json` |
| SQLite | `json`, or `text` (the mixin installs the JSON attribute type) |
| Mongoid | installed automatically as an `Array` field |

A `serialize` declaration on the history column is rejected – the lifecycle manages JSON (de)serialization itself, and a coder would double-encode every entry.

## `state`

```ruby
state :draft, initial: true
state :pending
state :cancelled
```

Symbols only. Exactly one state must be `initial: true` – zero or multiple raise at finalization. Duplicates raise at declaration.

The state column stores strings, and the mixin installs a model-level default, so `Order.new.state` is `"draft"` even without a DB default. Note that `order.state == :pending` is always `false` – compare with strings, or use [`in_state?`](/lifecycle/calling#checking-state).

## `transition`

```ruby
transition :submit, from: :draft,             to: :pending
transition :cancel, from: [:draft, :pending], to: :cancelled
transition :reopen, from: :cancelled,         to: :draft    # back-transitions OK
transition :touch,  from: :pending,           to: :pending  # self-transitions OK
```

`from:` takes a symbol or array of symbols, `to:` a single symbol; both must reference declared states (checked at finalization). Names are unique – the same `from`/`to` pair under different names is fine and useful (`approve` vs `auto_approve`).

Names must not end in `!` or `?` (those suffixes belong to the dispatch forms), and must not collide with a method on the lifecycle accessor – including methods inherited from `Object`, because `record.lifecycle.tap` would call `Kernel#tap`, never your transition:

```
Order::Lifecycle declares transition :tap, but :tap is a reserved lifecycle
method (defined on Dex::Lifecycle::Accessor or its ancestors, including
Object). The safe form `record.lifecycle.tap` would never dispatch to the
transition. Choose a different name.
```

## The mixin

```ruby
class Order < ApplicationRecord
  include Order::Lifecycle.mixin
end
```

Including the mixin finalizes the lifecycle, detects the backend from the model's connection, verifies the schema, and installs the `lifecycle` accessor, the state inclusion validation, the [scopes](/lifecycle/scopes), and the flush hooks. All checks fail loud:

- Including a mixin into a model other than the declared `model` (or a subclass of it) raises.
- Including a second lifecycle into the same model raises – a model has exactly one lifecycle.
- A model that already defines its own `#lifecycle` method raises.

Because the mixin reads the model's schema at include time, the model class needs a database connection and an up-to-date table when it loads. In a Rails app with lazy autoloading this is a non-issue; if you eager-load models in an environment without a migrated database (a fresh CI container running `db:migrate`, an asset-precompile-only build), load order matters – the same constraint as any gem that validates schema at boot.

## Finalization

Lifecycles finalize lazily on first use (`mixin`, `contract`, `to_h`). Finalization verifies the whole declaration: a model is declared, exactly one initial state exists, every transition references declared states, every guard and callback references a declared transition. Errors name the class and the fix:

```
Order::Lifecycle declares transition :submit with from: :nonexistent, but
:nonexistent is not a declared state. Declared states: draft, pending,
cancelled.
```

## Inheritance

A child lifecycle inherits the parent's full declaration set and may add to it:

```ruby
class Base::Lifecycle < Dex::Lifecycle
  model Order
  state :draft, initial: true
  state :active
  transition :activate, from: :draft, to: :active
end

class Premium::Lifecycle < Base::Lifecycle
  state :suspended
  transition :suspend, from: :active, to: :suspended

  guard :activate, :not_verified, "Account must be verified" do
    !record.verified?
  end
end
```

The rules:

- **States and transitions are append-only.** Re-declaring a parent's state or transition raises – no silent override of `initial:`, no silent widening of `from:`. To extend the reachable `from:` states, widen the declaration on the parent.
- **Guards and callbacks append, parent first.** A child guard on a parent's transition runs after the parent's guards. Guard codes stay unique per transition across the chain.
- **`model`, `history`, and `description` may be re-declared** by the child – useful when an abstract base lifecycle leaves `model` to its children.

Model inheritance needs nothing special: include the mixin on the parent model and STI subclasses get `lifecycle` through ordinary method lookup.
