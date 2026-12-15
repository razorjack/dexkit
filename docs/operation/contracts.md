---
description: "Dex::Operation.contract lists the declared inputs, return type, errors, guards and authorization rules. Export them or inspect them in Ruby."
---

# Contracts

Use `contract` to inspect what an operation accepts and what callers can expect back. The contract is available without building an instance or running `perform`.

## Declaring a success type

Declare the type of the value returned by `perform` or passed to `success!`.

```ruby
class Employee::Find < Dex::Operation
  prop :employee_id, Integer

  success _Ref(Employee)

  def perform
    employee = Employee.find_by(id: employee_id)
    error!(:not_found) unless employee
    employee
  end
end

Employee::Find.new(employee_id: 1).call!  # => Employee instance (validated)
```

Dex checks every return value, including `nil`. Use `success _Nilable(String)` if `nil` is valid. A type mismatch raises `ArgumentError`.

The check runs after the operation's own transaction ends. It cannot undo committed writes. Put any validation that must prevent a write inside the transaction.

## Declaring error codes

Declare the codes that callers can handle.

```ruby
class Employee::Onboard < Dex::Operation
  prop :email, String

  error :email_taken, :invalid_email

  def perform
    error!(:email_taken) if Employee.exists?(email: email)
    Employee.create!(email: email)
  end
end
```

When error codes are declared, calling `error!` with an undeclared code raises `ArgumentError` – a programming mistake caught at runtime. See [Error Handling](/operation/errors#declared-error-codes) for details.

## Description

Use `description` to document what the operation does, and `desc:` on individual props for per-field documentation. These flow into contract introspection, JSON Schema export, and LLM tool definitions – see [Registry & Export](/tooling/registry) for the full story.

```ruby
class Employee::Onboard < Dex::Operation
  description "Onboard a new employee"

  prop :name, String, desc: "Full legal name"
  prop :email, String, desc: "Corporate email address"

  def perform
    Employee.create!(name: name, email: email)
  end
end
```

## Introspecting with .contract

The class method `contract` returns a frozen object.

```ruby
Employee::Onboard.contract
# => #<data Dex::Operation::Contract
#      params={email: String},
#      success=nil,
#      errors=[:email_taken, :invalid_email],
#      guards=[],
#      error_definitions=[...],
#      authorization=:undeclared,
#      annotations={}>
```

Read the fields directly when you need the Ruby types.

| Field | Type | Description |
|---|---|---|
| `params` | `Hash{Symbol => Type}` | Declared properties and their types |
| `success` | Type or `nil` | Declared success type |
| `errors` | `Array<Symbol>` | Declared error codes (includes guard codes) |
| `guards` | `Array<Hash>` | Guard metadata (name, message, requires) |
| `error_definitions` | `Array<Hash>` | The complete error catalog: `{ code:, message:, sources:, ambiguous: }` – see [Errors](/operation/errors#the-full-error-catalog) |
| `authorization` | Symbol | Stance: `:undeclared`, `:protected`, or `:open` – see [Authorization](/operation/authorization) |
| `annotations` | Hash | Merged `annotate` metadata (see below) |

See [Guards](/operation/guards) for details on declaring and introspecting guards.

## Annotations

Use `annotate` for class metadata that can be represented in JSON. Dex freezes the metadata and merges it with inherited annotations. A subclass can override individual keys.

```ruby
class Order::Refund < Dex::Operation
  annotate destructive: true, category: "billing"
end

Order::Refund.annotations           # => { destructive: true, category: "billing" }
Order::Refund.contract.annotations  # => same
```

Annotations flow into [authorization](/operation/authorization) checks and scope requests (so policies can branch on them) and into contract export. They never enter public manifests automatically – [Kiosk](/tooling/kiosk) items declare their own. Non-JSON-safe values raise `ArgumentError` at declaration.

## Pattern matching on contracts

A contract supports pattern matching. Use `to_h` for its exported representation.

```ruby
Employee::Onboard.contract => { params:, success:, errors:, guards: }

params   # => { email: String }
success  # => nil
errors   # => [:email_taken, :invalid_email]
guards   # => []

Employee::Onboard.contract.to_h
# => {
#   name: "Employee::Onboard",
#   params: { email: { type: "String", required: true } },
#   errors: [:email_taken, :invalid_email],
#   error_definitions: [
#     { code: :email_taken, message: nil,
#       sources: [:declared], ambiguous: false },
#     { code: :invalid_email, message: nil,
#       sources: [:declared], ambiguous: false }
#   ],
#   authorization: :undeclared,
#   pipeline: [:trace, :result, :guard, :transaction, :rescue, :callback],
#   settings: { transaction: { enabled: true } }
# }
```

For export, `to_h` converts types to strings, marks required props and includes `name`, `pipeline`, `settings` and `authorization`. It includes `success` when declared and omits empty `guards`, `error_definitions` and `annotations`. Read `contract.params`, `contract.success` and `contract.guards` directly for the original Ruby objects.

## Inheritance

A subclass inherits its parent's error codes and can add more.

```ruby
class Operation < Dex::Operation
  error :unauthorized
end

class Employee::Onboard < Operation
  error :email_taken

  def perform
    error!(:unauthorized)  # works – inherited from parent
    error!(:email_taken)   # works – declared on this class
  end
end

Employee::Onboard.contract.errors  # => [:unauthorized, :email_taken]
```

Success types also inherit – a child class can override the parent's success type.

See [Registry and export](/tooling/registry) for bulk export and [Kiosk](/tooling/kiosk) for selecting inputs and errors to share with external callers.
