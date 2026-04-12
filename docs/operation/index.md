---
description: Dex::Operation — service objects with typed inputs, structured error handling, and a configurable middleware pipeline for transactions, callbacks, and async.
---

# Dex::Operation

Operations are service objects that encapsulate a single business action. They bring typed properties, error handling, transactions, callbacks, and more – all in a clean, composable API.

## Basic anatomy

```ruby
class Employee::Onboard < Dex::Operation
  prop :name, String
  prop :email, String

  def perform
    Employee.create!(name: name, email: email)
  end
end
```

Every operation has a `perform` method that contains the business logic. Properties declared with `prop` become the operation's inputs – typed, validated, and available as instance methods.

## Calling an operation

```ruby
# Ok/Err result – pattern-match or branch on .ok?
result = Employee::Onboard.call(name: "Alice", email: "alice@example.com")

# Raw value – raises Dex::Error on failure
employee = Employee::Onboard.call!(name: "Alice", email: "alice@example.com")

# Two-step form (needed for .async)
result = Employee::Onboard.new(
  name: "Alice",
  email: "alice@example.com"
).call
```

`.call` returns `Ok` or `Err`. `.call!` returns the raw value or raises. Both are available at class and instance level. The two-step form is required when chaining `.async.call`. See [Call & Results](/operation/calling-convention) for the full story, including the fire-and-forget warning.

## What happens when you call

Behind the scenes, `call` doesn't just run `perform` – it runs it through a pipeline of middleware layers. The default pipeline, from outermost to innermost:

```
trace > result > guard > transaction > rescue > callbacks > perform
```

Each step wraps the next one. Transactions wrap your database calls. Callbacks hook into the lifecycle. Errors are caught and converted. You get all of this out of the box, and every step can be configured or disabled.

## Return values

Whatever `perform` returns is the operation's return value:

```ruby
class Employee::BadgeLabel < Dex::Operation
  prop :first, String
  prop :last, String

  def perform
    "#{first} #{last}"
  end
end

Employee::BadgeLabel.call(first: "John", last: "Doe")  # => "John Doe"
```

You can also halt early with `success!` or `error!` – see [Error Handling](/operation/errors) for the full story.

## Inheritance

Operations are regular Ruby classes, so inheritance works as expected:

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

Settings, callbacks, error declarations, and pipeline steps all inherit from parent classes. Child classes can override or extend anything.

## Your app's Operation base class

When several operations share configuration – a callback, a guard, a custom layer – hoist it onto a shared base class. The canonical home is `app/operations/operation.rb`, and the canonical name is just `Operation`:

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

`class Order::Place < Operation` reads like the code you'd want to write. The file path (`app/operations/operation.rb`) carries the "this is your app's base" signal – no `Application` prefix needed.

If a top-level `Operation` collides with another gem's constant, qualify it: `class MyApp::Operation < Dex::Operation`, and have subclasses inherit from `MyApp::Operation`. But default to the bare name – most apps don't collide.

::: tip Computations?
If your class computes a value – no database writes, no external API calls – see [Dex::Func](/func/). Same props, same errors, same `call` – but without transactions, callbacks, or async. The minimal surface tells readers "this class computes, it doesn't mutate."
:::

## What's next

- [Properties & Types](/operation/properties) – defining inputs with type validation
- [Ambient Context](/operation/context) – auto-fill props from `current_user`, `locale`, etc.
- [Guards](/operation/guards) – inline precondition checks before `perform`
- [Error Handling](/operation/errors) – `error!`, `success!`, `rescue_from`
- [Call & Results](/operation/calling-convention) – `call` vs `call!`, pattern matching, fire-and-forget warning
- [Callbacks](/operation/callbacks) – `before`, `after`, `around`
- [Transactions](/operation/transactions) – automatic database transactions
- [Async](/operation/async) – background execution via ActiveJob
- [Tracing](/operation/tracing) – automatic execution IDs, trace stacks, and actor tracking
- [Middleware](/operation/pipeline) – customize the execution pipeline
- [Recipes](/operation/recipes/) – copy-ready layers: advisory locking, idempotency, outcome recording
- [Contracts](/operation/contracts) – introspect declared props, errors, and guards
- [Explain](/operation/explain) – preflight check: context, guards, keys, and settings in one call
- [Registry & Export](/tooling/registry) – description DSL, class registry, contract export as hash or JSON Schema
- [LLM Tools](/tool/) – turn operations and queries into LLM-callable tools via ruby-llm
- [Testing](/operation/testing) – helpers, assertions, and stubbing
