---
description: Dex::Operation contracts — introspect declared inputs, success types, error codes, and guards programmatically or as JSON Schema.
---

# Contracts

Contracts let you declare and introspect an operation's interface – what it accepts, what it returns, and which errors it can raise.

## Declaring a success type

Use `success` to declare the expected return type. The return value of `perform` is validated at runtime:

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

Returning a mismatched type raises `ArgumentError` immediately. `nil` is validated too – if the declared type doesn't accept `nil`, returning `nil` raises. Declare `success _Nilable(String)` when `nil` is a valid result.

One timing detail: the validation runs at the outer edge of the pipeline, after the transaction has committed. A success type violation means `perform` completed and its work persisted – the raise reports a broken declaration (or a wrong return value), it doesn't undo valid committed work. Treat it as a bug report about the contract, not a rollback mechanism.

## Declaring error codes

Use `error` to declare which error codes the operation may raise:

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

Every operation exposes a `.contract` class method that returns a frozen `Contract` data object:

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

The contract fields:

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

`annotate` attaches class-level metadata to the operation – JSON-safe, deep-frozen, merged across inheritance (child keys override parent keys):

```ruby
class Order::Refund < Dex::Operation
  annotate destructive: true, category: "billing"
end

Order::Refund.annotations           # => { destructive: true, category: "billing" }
Order::Refund.contract.annotations  # => same
```

Annotations flow into [authorization](/operation/authorization) checks and scope requests (so policies can branch on them) and into contract export. They never enter public manifests automatically – [Kiosk](/tooling/kiosk) items declare their own. Non-JSON-safe values raise `ArgumentError` at declaration.

## Pattern matching on contracts

`Contract` is a `Data.define`, so it supports pattern matching and `to_h`:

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

`to_h` is the export shape, not the raw `Data` fields: types are serialized to
strings, props carry `required:`, and it adds `name:`, `pipeline:`, and
`settings:`. `success:` appears only when a success type is declared (as a
string), and `guards:`, `error_definitions:`, and `annotations:` only when
non-empty; `authorization:` always appears. For the raw values –
`params` as live type objects, `success` as the type, `guards` as definition
hashes – read the `Contract` fields directly (`contract.params`,
`contract.success`, `contract.guards`).

## Inheritance

Contracts inherit from parent classes. A child class's declared errors are merged with the parent's:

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

## Use cases

Contracts are useful for:

- **Documentation** – describe intent at the class level, not just in comments
- **Testing** – assert the contract without calling the operation by reading `MyOp.contract` directly in a test
- **Tooling** – build admin panels, API docs, or monitoring dashboards from contract data
- **Export** – serialize contracts as hashes or JSON Schema for external tools (see [Registry & Export](/tooling/registry))
- **LLM integration** – turn operations and queries into LLM-callable tools (see [Tool](/tool/))
- **Catching mistakes** – typos in error codes and wrong return types are caught at runtime
