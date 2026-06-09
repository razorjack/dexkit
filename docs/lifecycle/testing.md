---
description: Testing Dex::Lifecycle – assert_transition, assert_transition_fails, assert_history_includes, assert_staged, and transactional fixture notes.
---

# Testing

```ruby
class Order::LifecycleTest < ActiveSupport::TestCase
  include Dex::Lifecycle::TestHelpers   # or the all-in-one Dex::TestHelpers
end
```

## Assertions

```ruby
# transitions succeed
assert_transition order, :submit
assert_transition order, :submit, to: "pending"   # also verifies the target

# transitions fail
assert_transition_fails order, :ship
assert_transition_fails order, :ship, code: :invalid_transition
assert_transition_fails order, :submit, code: :no_items   # guard failure

# availability (state + guards, no side effects)
assert_can_transition order, :submit
refute_can_transition order, :ship

# state
assert_in_state order, :pending
assert_in_state order, :pending, :confirmed   # in any of these

# history
assert_history_includes order, state: "pending", via: "submit"
assert_history_includes order, via: "cancel", meta: { agent_id: 7 }

# staging
assert_staged order                  # at least one staged transition
assert_staged order, :submit         # this transition is staged
assert_staged order, :submit, :confirm  # exact staged list, in order
refute_staged order
```

Failure messages carry the relevant state: `assert_transition` reports the error message of the unexpected failure, `assert_history_includes` dumps the actual entries. Note that `assert_transition` and `assert_transition_fails` actually execute the transition – an `assert_transition_fails` that unexpectedly succeeds has changed the record.

A full example:

```ruby
class Order::LifecycleTest < ActiveSupport::TestCase
  include Dex::Lifecycle::TestHelpers

  test "submit moves a draft order to pending" do
    order = orders(:draft_with_items)
    assert_transition order, :submit, to: "pending"
    assert_history_includes order, state: "pending", via: "submit"
  end

  test "submit is blocked without items" do
    order = orders(:empty_draft)
    assert_transition_fails order, :submit, code: :no_items
    assert_in_state order, :draft
  end

  test "history records the actor" do
    order = orders(:draft_with_items)
    Dex::Trace.start(actor: { type: "user", id: "42" }) do
      order.lifecycle.submit!
    end
    actor = order.lifecycle.history.last.trace.find { it["type"] == "actor" }
    assert_equal "42", actor["id"]
  end
end
```

## `after` callbacks and transactional fixtures

`after` callbacks fire from `after_commit`, and inside Rails' transactional test fixtures nothing ever commits – the test transaction rolls back. So in a default Rails test, `order.lifecycle.submit!` runs guards, `before` callbacks, and the save, but `after :submit` does not fire.

Options, in order of preference:

1. **Assert the state and history, not the side effect** – the side effect belongs to the callback's own test.
2. **Test the side effect through the callback context directly** in a test with `self.use_transactional_tests = false`.
3. Use a commit-callback test helper (e.g. Rails 7.1+ `ActiveRecord::TestFixtures#after_teardown` strategies or gems that fire `after_commit` in tests) if your app already standardizes on one.

This is standard `after_commit` behavior, not a lifecycle quirk – the same applies to any model callback.
