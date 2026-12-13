---
description: Dex::Operation properties — declare typed inputs as required, optional, arrays, unions, or model references using Literal's type system.
---

# Properties & Types

Properties are the inputs to your operation. They're declared with `prop` (required) or `prop?` (optional), validated at instantiation, and accessible as instance methods.

## Required properties

```ruby
class Order::SendConfirmation < Dex::Operation
  prop :to, String
  prop :subject, String
  prop :body, String

  def perform
    ConfirmationMailer.send(to: to, subject: subject, body: body)
  end
end

Order::SendConfirmation.new(
  to: "alice@example.com", subject: "Hi",
  body: "Hello!"
).call
```

Bad inputs are rejected immediately – you never enter `perform` with them. A missing required property raises `ArgumentError: missing keyword: :name` (plain Ruby keyword enforcement); a wrongly-typed value raises `Literal::TypeError`.

## Optional properties

Use `prop?` for optional inputs. They default to `nil` unless you provide a `:default`:

```ruby
class Product::Create < Dex::Operation
  prop :title, String
  prop? :description, String                     # defaults to nil
  prop? :status, String, default: "draft"         # defaults to "draft"

  def perform
    Product.create!(title: title, description: description, status: status)
  end
end

Product::Create.new(title: "Widget").call  # description: nil, status: "draft"
```

## Type system

Types are powered by the [literal](https://github.com/joeldrapper/literal) gem. Plain Ruby classes work as types, plus you get type constructors for more expressive validations. These constructors are available inside operation class bodies:

| Constructor | Meaning | Example |
|---|---|---|
| `String`, `Integer`, etc. | Exact class match | `prop :name, String` |
| `_Nilable(T)` | `T` or `nil` | `prop :bio, _Nilable(String)` |
| `_Array(T)` | Array of T | `prop :tags, _Array(String)` |
| `_Integer(range)` | Integer in range | `prop :age, _Integer(0..150)` |
| `_Union(...)` | One of several values | `prop :currency, _Union("USD", "EUR")` |
| `_Ref(Model)` | Model reference (see below) | `prop :customer, _Ref(Customer)` |

```ruby
class Order::Refund < Dex::Operation
  prop :amount, _Integer(1..)
  prop :currency, _Union("USD", "EUR", "GBP")
  prop :note, _Nilable(String)
  prop :tags, _Array(String), default: -> { [] }

  def perform
    # amount is guaranteed to be a positive Integer
    # currency is guaranteed to be one of the three strings
    # ...
  end
end
```

The type argument is validated at declaration. A literal value (`prop :age, 123`) or a missing type (`prop :age, nil`) raises `ArgumentError` right away – a type must be something that implements `===` (a Class, a Literal type, a Range, a Regexp, and so on), not a value.

## Model references with `_Ref`

`_Ref(Model)` is a special type for model references. It accepts either a model instance or an ID, and automatically finds the record:

```ruby
class Order::Cancel < Dex::Operation
  prop :order, _Ref(Order)
  prop :customer, _Ref(Customer)

  def perform
    order.update!(cancelled: true, cancelled_by: customer)
  end
end

# Both work – pass an instance or an ID
Order::Cancel.new(order: Order.find(1), customer: current_customer).call
Order::Cancel.new(order: 1, customer: 42).call
```

Inside `perform`, the property is always a model instance – the lookup happens during initialization.

Every ref shape coerces IDs: `_Ref(Model)`, `_Nilable(_Ref(Model))` (and `prop?`), `_Array(_Ref(Model))`, and their combinations `_Nilable(_Array(...))` and `_Array(_Nilable(...))` all accept instances or IDs – arrays element-wise. The same applies to Func, Event, and Query props:

```ruby
prop :orders, _Array(_Ref(Order))

Order::BulkCancel.new(orders: [1, 2, 3]).call   # IDs resolved per element
```

A `_Ref` nested in any other type (`_Set(_Ref(Order))`, `_Array(_Array(_Ref(Order)))`, `_Union(_Ref(Order), String)`, `_Hash(String, _Ref(Order))`) raises `ArgumentError` at declaration.

### Optional refs

```ruby
class Employee::Update < Dex::Operation
  prop :employee, _Ref(Employee)
  prop? :department, _Ref(Department)   # can be nil

  def perform
    employee.update!(department: department) if department
  end
end

Employee::Update.new(employee: 1, department: nil).call  # works fine
```

### Locking refs

Pass `lock: true` to acquire a row lock (`SELECT ... FOR UPDATE`) on the
referenced record:

```ruby
class Order::Debit < Dex::Operation
  prop :order, _Ref(Order, lock: true)

  def perform
    order.update!(balance: order.balance - 100)
  end
end

Order::Debit.new(order: 42).call
```

The lock is acquired **inside the operation's transaction**, right after it
opens and before `perform` runs – not during `new(...)`. This is what makes
the lock actually protect `perform`: a lock taken during construction (before
the transaction) would be released before the work runs. Records are locked
via `lock!`, which also reloads them, so `perform` sees fresh data under the
lock. When several props are lock-flagged, they lock in prop-declaration
order – a deterministic order that reduces deadlock risk between concurrent
operations.

Instances passed directly are re-locked too, since the caller's copy may be
stale:

```ruby
order = Order.find(42)
Order::Debit.new(order: order).call  # order.lock! runs in the transaction
```

`lock: true` is only supported on `Dex::Operation` props – it needs a
transaction pipeline, so `Dex::Func`, `Dex::Event`, and `Dex::Query` reject
it at declaration. If the operation's transaction is disabled
(`transaction false`, or no database adapter), declaring a lock-flagged ref
raises `ArgumentError` at call time: row locks require a transaction.

`lock: true` requires a model class that responds to `.lock` (ActiveRecord
models). Mongoid documents do not support row locks and raise `ArgumentError`
at declaration time.

### Scoped refs

Pass `scope: :authorized` to resolve the ID through the current principal's
authorized scope instead of a global `Model.find`:

```ruby
class Order::Cancel < Dex::Operation
  prop :order, _Ref(Order, scope: :authorized, to: :cancel)

  def perform
    order.update!(cancelled: true)
  end
end
```

The configured authorization bridge provides the scope; an ID outside it is
publicly indistinguishable from a nonexistent one – the same not-found either
way, so scoped refs never leak record existence. Options (all require
`scope: :authorized`):

| Option | Meaning |
|---|---|
| `to:` | Action for the scope request (defaults to the derived operation action) |
| `with:` | Explicit policy class |
| `namespace:` | Policy namespace module |
| `scope_name:` / `scope_type:` | Named/typed scope selection for bridges that support them |

Scoped refs combine with `lock: true` – the record is reacquired under the row
lock inside the transaction, still through the principal's scope. See
[Authorization](/operation/authorization) for the full scoped-ref story:
bridges, re-resolution under the current principal, and locking semantics.

## Serialization

Properties serialize cleanly for async jobs. Ref types serialize as IDs, everything else uses `.as_json`:

```ruby
class Order::Charge < Dex::Operation
  prop :customer, _Ref(Customer)
  prop :amount, Integer

  def perform
    # ...
  end
end

op = Order::Charge.new(customer: 42, amount: 100)
# Internal serialization: {"customer" => 42, "amount" => 100}
```

Types like `Date`, `Time`, `BigDecimal`, and `Symbol` automatically survive the JSON round-trip when used with async – no manual conversion needed. Mongoid `BSON::ObjectId` ref IDs are serialized safely too.

## Reader visibility

By default, all properties have public readers. You can change this:

```ruby
class Shipment::Track < Dex::Operation
  prop :api_key, String, reader: :private

  def perform
    # api_key is accessible here (private method)
    call_api(api_key)
  end
end

op = Shipment::Track.new(api_key: "sk-123")
op.api_key  # => NoMethodError (private)
```

Dex reads props through their reader whatever its visibility, so `reader: :private` and `reader: :protected` props work with `props_to_h` and async payloads, `explain`, record authorization, locked refs, and Query filters and `to_params`. A reader you override is used there too. With `reader: false`, Dex reads the instance variable.

## Property descriptions

Add `desc:` to document what a property represents. Descriptions appear in [contract export](/tooling/registry#exporting-contracts), JSON Schema output, and LLM tool definitions:

```ruby
class Order::Place < Dex::Operation
  prop :customer, _Ref(Customer), desc: "The customer placing the order"
  prop :quantity, _Integer(1..), desc: "Number of units (minimum 1)"
  prop? :note, String, desc: "Optional note for the warehouse"

  def perform
    # ...
  end
end
```

`desc:` works on both `prop` and `prop?`. It's purely for introspection – it has no effect on validation or runtime behavior.

## Reserved names

A few names are reserved and can't be used as property names: `call`, `call!`, `perform`, `async`, `meta`, `initialize`, `props_to_h`, `after_commit`, `principal`, `actor`. Using them raises `ArgumentError` at class definition time.
