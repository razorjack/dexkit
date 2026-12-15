---
description: "Dex::Operation test helpers run operations in Minitest, check permissions and guards, stub dependencies and inspect recorded calls."
---

# Testing

Test the result of a call and its effects. When the operation delegates to another operation, you can inspect the nested call or stub it for the duration of a test.

## Setup

```ruby
# test/test_helper.rb
require "dex/operation/test_helpers"

class Minitest::Test
  include Dex::Operation::TestHelpers
end
```

Including `Dex::Operation::TestHelpers` installs the test wrapper and clears the call log between tests. For the combined helpers, see [Test setup](/guide/installation#test-setup).

## Subject declaration

Set a default operation for the test class with `testing`.

```ruby
class OnboardEmployeeTest < Minitest::Test
  testing Employee::Onboard

  def test_onboards_employee
    result = call_operation(name: "Alice", email: "alice@example.com")
    assert_ok result
  end
end
```

With `testing`, you don't need to pass the class to every helper call. You can still pass an explicit class when needed.

## Calling operations

Choose the helper that matches how your caller handles errors.

```ruby
# Returns Ok or Err (captures Dex::Error)
result = call_operation(name: "Alice")

# Returns the raw value or raises Dex::Error
value = call_operation!(name: "Alice")

# Explicit class (overrides `testing` subject)
result = call_operation(Employee::Onboard, name: "Alice")
```

## Result assertions

```ruby
# Assert success
assert_ok result                     # passes if Ok
assert_ok result, expected_value     # also checks the value
assert_ok(result) { |value|          # block form for complex checks
  assert_equal "Alice", value.name
}

# Assert failure
assert_err result, :not_found                         # checks error code
assert_err result, :fail, message: "went wrong"       # checks message (exact)
assert_err result, :fail, message: /went wrong/       # checks message (regex)
assert_err result, :fail, details: { field: "email" } # checks details
assert_err(result, :fail) { |error|                   # block form
  assert_includes error.message, "wrong"
}
```

On failure the assertions report the actual result.

## Guard assertions

Check the guards without calling `perform`.

```ruby
# Assert the operation is callable (all guards pass)
assert_callable(customer: customer, product: product, quantity: 1)

# Assert a specific guard fails
refute_callable(:out_of_stock, product: out_of_stock_product, customer: customer, quantity: 1)

# With explicit class
assert_callable(Order::Place, customer: customer, product: product, quantity: 1)
refute_callable(Order::Place, :credit_exceeded, customer: over_limit, product: product, quantity: 1)
```

Pass several codes to assert that each of them fails: `refute_callable(:out_of_stock, :credit_exceeded, ...)` requires both guards to fire.

Guard failures on the normal `call` path produce the same `Dex::Error` as `error!`, so `assert_err` works for testing that a guard blocks execution.

## Authorization assertions

Set the principal with `Dex.with_actor` before testing an [authorization rule](/operation/authorization).

```ruby
def test_owner_can_cancel
  Dex.with_actor(owner) do
    assert_operation_authorized Order::Cancel, order: order.id
  end
end

def test_stranger_is_denied
  Dex.with_actor(stranger) do
    assert_operation_denied Order::Cancel, order: order.id
  end
end
```

`assert_operation_authorized(klass, **params)` runs `authorized?`, which can read records and evaluate policies. `assert_operation_denied` calls the operation and returns the `Dex::NotAuthorized` exception. If the call unexpectedly succeeds, it can perform writes.

```ruby
denial = assert_operation_denied(Order::Cancel, order: order.id)
assert_equal "user", denial.actor_descriptor[:type]
```

Pass a block to check a call made by another object.

```ruby
assert_operation_denied { Order::Cancel.call(order: order.id) }
assert_operation_authorized { Order::Cancel.call!(order: order.id) }
```

Set the principal with `Dex.with_actor`. Without one, the policy receives `nil` and decides whether to allow an anonymous call.

## Stubbing

Replace an operation for the duration of a block.

```ruby
stub_operation(Order::SendConfirmation, returns: true) do
  result = call_operation!(name: "Alice")
  # Stubs Order::SendConfirmation.call to return true
  # without executing perform
end

stub_operation(Order::Charge, error: :timeout) do
  result = call_operation(amount: 100)
  assert_err result, :timeout
end

# Error stub with full details
stub_operation(Order::SendConfirmation, error: { code: :failed, message: "SMTP down" }) do
  result = call_operation(name: "Alice")
  assert_err result, :failed, message: "SMTP down"
end
```

Stubs are scoped to the block and automatically cleared afterward. Nesting stubs of the same class restores the outer stub when the inner block exits. Stubbed calls are still recorded to `TestLog`, so spies and TestLog assertions see them with their stubbed result.

## Spying

Use a spy to inspect a call while letting the operation run.

```ruby
spy_on_operation(Order::SendConfirmation) do |spy|
  call_operation!(name: "Alice")

  assert spy.called?
  assert spy.called_once?
  assert_equal 1, spy.call_count
  assert spy.called_with?(email: "alice@example.com")

  spy.last_result  # => Ok or Err
end
```

## Async assertions

Include `ActiveJob::TestHelper` in your test class.

```ruby
class SendConfirmationTest < Minitest::Test
  include ActiveJob::TestHelper

  testing Order::SendConfirmation

  def test_enqueues_job
    assert_enqueues_operation(Order::SendConfirmation) do
      Order::SendConfirmation.new(order_id: 123).async.call
    end
  end

  def test_does_not_enqueue
    refute_enqueues_operation { some_action }
  end
end
```

Both accept a block containing the code that should (or shouldn't) enqueue an operation job.

## TestLog

`Dex::TestLog` records calls during a test, including nested and stubbed calls. Dex clears the log between tests.

```ruby
Dex::TestLog.calls                                    # => [Entry, ...]
Dex::TestLog.size                                     # => Integer
Dex::TestLog.empty?                                   # => true/false
Dex::TestLog.find(Employee::Onboard)                  # => entries
Dex::TestLog.find(Employee::Onboard, name: "Alice")   # filter by params
Dex::TestLog.summary                                  # human-readable
```

Each entry contains the following fields.

| Field | Type | Description |
|---|---|---|
| `type` | String | Always `"Operation"` |
| `name` | String | Operation class name |
| `operation_class` | Class | The operation class |
| `params` | Hash | Properties passed to the operation |
| `result` | Ok or Err | The outcome |
| `duration` | Float | Execution time in seconds |
| `execution_id` | String | Stripe-style execution ID |
| `trace_id` | String | Trace this operation participated in |
| `trace` | Array | Frames captured for this operation |
