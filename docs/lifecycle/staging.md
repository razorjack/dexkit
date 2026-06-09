---
description: Dex::Lifecycle staging – apply a transition in memory, combine it with other attribute changes, and persist everything in one save.
---

# Staging

Staging applies a transition to the record **in memory**: guards run, `before` callbacks run, the state and history columns change – but nothing is saved. The transition persists with the record's next save, and its `after` callbacks fire on that save's commit.

```ruby
order.title = "Updated title"
order.lifecycle.stage.submit(meta: { source: "api" })
order.save!
# one UPDATE persisting title, state, and history together;
# after :submit fires after the commit
```

No other Ruby state-machine library has this shape. It exists because a transition is often one part of a larger edit, and two UPDATEs where one would do means a torn intermediate state for anyone reading concurrently.

## The API

```ruby
order.lifecycle.stage.submit!(meta: {})  # raises on guard/invalid state
order.lifecycle.stage.submit(meta: {})   # Ok/Err

order.lifecycle.staged?              # => true
order.lifecycle.staged_transitions   # => [:submit]

order.lifecycle.unstage!             # revert everything staged
order.save!                          # or persist it
```

There is no `stage.can_submit?` – guard checks don't stage anything, so `record.lifecycle.can_submit?` is the only form (calling it on `stage` tells you exactly that).

## Building records with history

Stages chain, and each one resolves against the record's current in-memory state – including on a new record:

```ruby
order = Order.new(customer: customer)
order.lifecycle.stage.submit
order.lifecycle.stage.confirm
order.save!
# one INSERT: state="confirmed", history has both entries
# after_submit fires, then after_confirm, on commit
```

## Hard and staged mix freely

A hard transition on a record with pending stages saves everything – it's just a stage followed by `save!`:

```ruby
order.lifecycle.stage.submit   # staged
order.lifecycle.confirm!       # saves; flushes after_submit then after_confirm
```

## `unstage!`

Reverts the state and history columns through the backend's dirty tracking and clears the staged list:

```ruby
order.lifecycle.stage.submit
order.state                  # => "pending" (in memory)
order.lifecycle.unstage!
order.state                  # => "draft"
```

One caveat: `unstage!` restores the **lifecycle columns**. If a `before` callback mutated other attributes (`record.submitted_at = ...`), those changes survive – restore or reload them yourself if the stage was speculative.

## Timing rules

- **Guards and `before` run at stage time, not at save time.** If the record changes between stage and save, the guard is not re-evaluated. Stage close to the save.
- **`after` callbacks see the final committed state.** With chained stages, `after :submit` fires when `record.state` is already `"confirmed"` – use the context's `to` / `from` / `meta`, which are captured per staged transition.
- **Trace snapshots are captured at stage time.** The actor who staged the transition is the one in history, even if another caller triggers the save.
- **A failed save is not a flush boundary.** If `save` fails validation, the staged transitions stay pending (and the columns stay dirty, like any AR attribute) – fix and re-save to complete them, or `reload` / `unstage!` to discard. A rolled-back transaction *does* clear the staged list and fires nothing.
- **`reload` discards staged state** along with every other in-memory change.

Direct attribute writes bypass staging entirely: `order.state = "confirmed"` changes the column with no guards, no history, no callbacks. The lifecycle owns the mechanics only when you go through it.
