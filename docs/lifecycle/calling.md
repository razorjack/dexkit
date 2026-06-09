---
description: Calling Dex::Lifecycle transitions – bang and safe forms, can_x? checks, available_transitions, and metadata.
---

# Calling Transitions

Every lifecycle interaction goes through the `lifecycle` accessor. That keeps the model's namespace clean and makes call sites greppable – `grep -r '\.lifecycle\.'` finds every transition in the app.

For each declared transition `:submit`, the accessor responds to three forms:

```ruby
order.lifecycle.submit!     # transition, raise on failure
order.lifecycle.submit      # transition, return Ok/Err
order.lifecycle.can_submit? # check without side effects
```

## Bang form

```ruby
order.lifecycle.submit!                          # => "pending"
order.lifecycle.submit!(meta: { source: "api" }) # meta lands in history
```

Verifies the current state is in the transition's `from:` list, evaluates guards, runs `before` callbacks, writes the state and history columns, and calls `record.save!`. Returns the new state as a string. Raises `Dex::Error` with code `:invalid_transition` on a wrong-state call, or the guard's code when a guard fires:

```
Order::Lifecycle cannot transition Order#42 via :ship -- current state is
"pending", but :ship requires: confirmed. Available transitions from
"pending": confirm, cancel.
```

## Safe form

The non-bang form returns `Dex::Ok` wrapping the new state, or `Dex::Err` wrapping the error. With `include Dex::Match` you can pattern match on plain `Ok` / `Err`:

```ruby
case order.lifecycle.submit(meta: { source: "api" })
in Ok[state]
  redirect_to order, notice: "Submitted"
in Err(code: :no_items)
  redirect_to order, alert: "Add at least one item first"
in Err[error]
  redirect_to order, alert: error.message
end
```

The safe form catches `Dex::Error` only – invalid transitions and guard failures. Everything else propagates unchanged, which leads to the one behavior worth internalizing:

## The save is a real save

A transition persists through `record.save!`, and that save behaves like any other ActiveRecord save:

- **The full validation set runs.** If the record is invalid for reasons unrelated to the lifecycle, `submit!` raises `ActiveRecord::RecordInvalid` – and so does the safe `submit`, because `RecordInvalid` is not a `Dex::Error`.
- **All dirty attributes persist together.** If you assigned `order.internal_note = "..."` before calling `submit!`, the note is saved with the state change. That's a feature when used deliberately (see [Staging](/lifecycle/staging)) and a surprise when not.
- **A failed save leaves the transition applied in memory.** The state column behaves like any other attribute: after a `RecordInvalid`, the record still carries the new state and history entry as dirty attributes, and the transition's `after` callbacks are still pending. Fix the record and save to complete the transition, or `record.reload` to discard it.

## Checking state

```ruby
order.lifecycle.can_submit?    # from-state valid AND all guards pass
order.lifecycle.in_state?(:pending, :confirmed)  # symbols or strings
order.lifecycle.available_transitions            # => [:submit, :cancel]
```

`can_submit?` and `available_transitions` evaluate guard blocks, which may touch the database – fine for a detail view, worth caching if you render buttons for a list of records.

`in_state?` coerces both sides to strings. Prefer it over comparing `order.state` to a symbol, which is silently always `false`.

## Metadata

Any transition accepts `meta:` – a hash stored in the history entry and available to callbacks:

```ruby
order.lifecycle.cancel!(meta: { reason: "customer request", agent_id: 7 })
order.lifecycle.history.last.meta  # => { "reason" => "customer request", ... }
```

Keys and symbol values are stored as strings (JSON has no symbols), and the coercion happens on write, so an entry read before save matches one read after a reload. Guards do not receive `meta` – they decide whether a transition is structurally possible, which keeps `can_submit?` callable without arguments.

`meta:` is the only keyword a transition method accepts; a typo like `submit!(metta: ...)` raises `ArgumentError` instead of being silently dropped.
