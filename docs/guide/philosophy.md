---
description: "Why dexkit uses Ruby classes, typed inputs and runtime checks for operations, events, queries and forms."
---

# Design Philosophy

You should be able to tell what an operation expects, what it returns and how it can fail by reading the first few lines of its class. In dexkit, those declarations also tell the framework what to check at runtime.

## Start with just Ruby

A dexkit operation is a Ruby class with typed inputs and a `perform` method.

```ruby
class Order::Place < Dex::Operation
  prop :customer_id, Integer
  prop :product_id, Integer

  def perform
    Order.create!(customer_id: customer_id, product_id: product_id)
  end
end

Order::Place.new(customer_id: 42, product_id: 7).call
```

You decide how to organize the code inside `perform`. dexkit manages the transaction, traces the call and handles business errors. Use `call` to inspect the result or `call!` to get the order directly and raise on a business error.

As the rules for placing an order grow, you can add declarations to the same class.

```ruby
class Order::Place < Dex::Operation
  description "Place a new order for a customer"

  prop :customer, _Ref(Customer)
  prop :product, _Ref(Product)
  prop :quantity, _Integer(1..)

  context customer: :current_customer
  success _Ref(Order)
  error :out_of_stock

  guard :suspended_customer, "Customer account must be active" do
    customer.suspended?
  end

  def perform
    error!(:out_of_stock) unless product.in_stock?
    Order.create!(customer: customer, product: product, quantity: quantity)
  end
end
```

The customer can now come from the request context. The guard stops a suspended customer before `perform` runs. The stock check and the write still live together in `perform`.

## Declare intent, enforce mechanically

Once you declare the error codes an operation can return, callers can match on them. If a method uses an undeclared code, dexkit raises when it reaches that line.

```ruby
error :out_of_stock
error :payment_failed

def perform
  error!(:not_found)  # undeclared code
end
```

```
ArgumentError: Order::Place called error! with undeclared code :not_found.
Declared codes: [:out_of_stock, :payment_failed].
Declare it with `error :not_found` or use a declared code.
```

A test still has to exercise this branch. When it does, the mistake shows up where the operation calls `error!`, even if the caller happens to handle every error the same way.

## Prescriptive errors

dexkit checks declarations as Ruby loads the class. Where possible, the error message identifies the invalid argument and suggests a correction.

```ruby
prop :email, 123
# ArgumentError: Property :email expects a type (Class, Literal type,
# Range, Regexp - anything implementing ===), got the literal value
# 123 (Integer). Did you mean _Integer or Integer?

async queue: ""
# ArgumentError: Order::Place async queue: must be a non-blank Symbol
# or String, got "".

rescue_from RuntimeError
# ArgumentError: missing keyword: :as
```

For example, `rescue_from` needs an `as:` code because callers need to know which business error to handle. A declaration such as `rescue_from PaymentDeclined, as: :payment_failed` makes that mapping explicit. A diagnostic that names the missing option also helps a [coding agent](/guide/ai) correct the declaration.

## One vocabulary across patterns

Operations, functions, events and queries use `prop` and `prop?` for required and optional inputs. Forms use `field` and `field?` with Active Model so that a missing value can become a validation error next to the field.

Use `description` for a class and `desc:` for individual inputs. A `context` mapping lets you set `current_customer` once in a controller and use it wherever a class declares that mapping.

Each of these patterns has a [registry](/tooling/registry) of named classes. You can inspect their declarations with `to_h` and export schemas with `to_json_schema`.

## Batteries included, opt-out possible

With Active Record, operations run in a transaction by default. Set `transaction false` when the caller manages the transaction. Tracing assigns execution IDs and tracks nested calls without any configuration.

Add guards when callers need to check a precondition before running the operation. Use `async.call` to enqueue work through Active Job. If you also need to track the job's result, [configure a ticket store](/guide/installation#ticket-tracking-optional).

For features that depend on the application, the documentation includes working examples. The [advisory locking recipe](/operation/recipes/advisory-lock) shows how to choose a lock key and decide what to do when a call times out.
