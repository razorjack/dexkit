---
description: "Dex::Operation groups the inputs, business rules and writes for one action. Call it from a controller, a job or another operation."
---

# Dex::Operation

An operation groups the checks and writes for one action. For example, a controller and an import job can both call `Employee::Onboard` to create an employee.

## Defining an operation

```ruby
class Employee::Onboard < Dex::Operation
  prop :name, String
  prop :email, String

  def perform
    Employee.create!(name: name, email: email)
  end
end
```

Declare inputs with `prop`. Inside `perform`, read each input by name.

## Calling an operation

```ruby
# Ok/Err result – pattern-match or branch on .ok?
result = Employee::Onboard.new(
  name: "Alice", email: "alice@example.com"
).call

# Raw value – raises Dex::Error on failure
employee = Employee::Onboard.new(
  name: "Alice", email: "alice@example.com"
).call!
```

Use [`call`](/operation/calling-convention) to handle a business error as a result. Use `call!` when the caller needs the value or wants the error to raise.

## What happens when you call

Dex checks [authorization](/operation/authorization) before entering the default [pipeline](/operation/pipeline).

```
trace > result > guard > transaction > rescue > callbacks > perform
```

Each layer wraps the steps to its right. A failed guard stops the call before the transaction begins. An exception in a callback can roll back the transaction.

## Return values

On success, the value comes from `perform`.

```ruby
class Employee::BadgeLabel < Dex::Operation
  prop :first, String
  prop :last, String

  def perform
    "#{first} #{last}"
  end
end

Employee::BadgeLabel.new(first: "John", last: "Doe").call!  # => "John Doe"
```

You can also halt early with `success!` or `error!` – see [Error Handling](/operation/errors).

## Inheritance

A subclass can add rules to an existing operation.

```ruby
class Read < Dex::Operation
  transaction false  # disable transactions for all children
end

class Employee::Find < Read
  prop :id, Integer

  def perform
    Employee.find(id)
  end
end
```

Subclasses inherit settings, callbacks, declared errors and pipeline steps.

## Your app's Operation base class

Share callbacks, guards and settings in an application base class.

```ruby
# app/operations/operation.rb
class Operation < Dex::Operation
  # shared configuration goes here
end

# app/operations/order/place.rb
class Order::Place < Operation
  # ...
end
```

If another gem defines `Operation`, use a name such as `MyApp::Operation` for your base class.

For a calculation such as a shipping estimate, see [`Dex::Func`](/func/). It uses the same arguments and results with a smaller API.

## What's next

- [Properties & Types](/operation/properties) – defining inputs with type validation
- [Ambient Context](/operation/context) – auto-fill props from `current_user`, `locale`, etc.
- [Guards](/operation/guards) – inline precondition checks before `perform`
- [Error Handling](/operation/errors) – `error!`, `success!`, `rescue_from`
- [Authorization](/operation/authorization) – `authorize`, identity, policy bridges, and scoped references
- [Call & Results](/operation/calling-convention) – choosing how to handle a result or exception
- [Callbacks](/operation/callbacks) – `before`, `after`, `around`
- [Transactions](/operation/transactions) – automatic database transactions
- [Async](/operation/async) – background execution via ActiveJob
- [Tracing](/operation/tracing) – automatic execution IDs, trace stacks, and actor tracking
- [Middleware](/operation/pipeline) – customize the execution pipeline
- [Recipes](/operation/recipes/) – advisory locks, idempotency, recording and validation errors
- [Contracts](/operation/contracts) – introspect declared props, errors, and guards
- [Explain](/operation/explain) – inspect a call without running `perform`
- [Registry & Export](/tooling/registry) – description DSL, class registry, contract export as hash or JSON Schema
- [Kiosk](/tooling/kiosk) – choose which operations and queries external callers can use
- [LLM Tools](/tool/) – render a kiosk's visible items as RubyLLM tools
- [Testing](/operation/testing) – helpers, assertions and stubs
