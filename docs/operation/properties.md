---
description: "Dex::Operation declares typed inputs with prop and prop?. Use model references to load records by ID, restrict access or lock rows."
---

# Properties & Types

Declare each input with `prop` or `prop?`. Dex checks the values when you build the operation, before `perform` runs.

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

## Optional properties

An optional input declared with `prop?` defaults to `nil` unless you set `default:`.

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

Pass a Ruby class for a simple type check. The [Literal](https://github.com/joeldrapper/literal) constructors below let you constrain a value or its elements.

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

Use `_Ref(Model)` to accept either a saved record or its ID.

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

Dex resolves IDs when you build the instance. Optional and array types can wrap a reference, including `_Nilable(_Array(_Ref(Order)))` and `_Array(_Nilable(_Ref(Order)))`. Dex resolves each element separately. This also applies to functions, events and queries.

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

Use `lock: true` to acquire a row lock before changing the record.

```ruby
class Order::Debit < Dex::Operation
  prop :order, _Ref(Order, lock: true)

  def perform
    order.update!(balance: order.balance - 100)
  end
end

Order::Debit.new(order: 42).call
```

Dex calls `lock!` after opening the operation's transaction and before `perform`. It reloads the records, including instances you passed directly, and locks them in prop declaration order. Guards run earlier, so repeat any checks that must hold under lock in `perform`.

```ruby
order = Order.find(42)
Order::Debit.new(order: order).call  # order.lock! runs in the transaction
```

Only operation props support `lock: true`. The model must support `.lock`. Mongoid documents and declarations on functions, events or queries raise `ArgumentError` at declaration. A disabled or unavailable transaction raises `ArgumentError` when you call the operation.

### Scoped refs

Use `scope: :authorized` to resolve the ID through the current principal’s scope.

```ruby
class Order::Cancel < Dex::Operation
  prop :order, _Ref(Order, scope: :authorized, to: :cancel)

  def perform
    order.update!(cancelled: true)
  end
end
```

The authorization bridge supplies the scope. A missing ID and an inaccessible record produce the same error. These options require `scope: :authorized`.

| Option | Meaning |
|---|---|
| `to:` | Action for the scope request (defaults to the derived operation action) |
| `with:` | Explicit policy class |
| `namespace:` | Policy namespace module |
| `scope_name:` / `scope_type:` | Named/typed scope selection for bridges that support them |

With `lock: true` Dex reacquires the record through the current principal's scope inside the transaction. See [Scoped references](/operation/authorization#scoped-references) for the checks Dex repeats.

## Serialization

For [async jobs](/operation/async), Dex serializes model references as IDs. The worker loads the corresponding records.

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

Readers are public by default. Change the visibility for an individual prop with `reader:`.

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

Dex uses the reader even if it's private, protected or overridden. This affects `props_to_h`, job arguments, `explain`, authorization, locking, query filters and `to_params`. With `reader: false` Dex reads the instance variable. Reader visibility doesn't redact serialized values.

## Property descriptions

Set `desc:` to document a prop in the [contract export](/tooling/registry#exporting-contracts), JSON Schema and tool definitions.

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

Both `prop` and `prop?` accept `desc:`. The description doesn't affect validation.

## Reserved names

A few names are reserved and can't be used as property names: `call`, `call!`, `perform`, `async`, `meta`, `initialize`, `props_to_h`, `after_commit`, `principal`, `actor`. Using them raises `ArgumentError` at class definition time.
