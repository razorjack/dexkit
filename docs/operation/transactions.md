---
description: "Dex::Operation uses transactions for Active Record writes. Control rollback, nested calls and the timing of after_commit callbacks."
---

# Transactions

With an active transaction adapter, Dex wraps the operation's writes in a transaction. A business error or exception during those writes rolls them back.

## Default behavior

Active Record transactions are enabled by default.

```ruby
class Order::Place < Dex::Operation
  def perform
    order = Order.create!(total: 100)
    LineItem.create!(order: order, product: "Widget")
    Payment.create!(order: order, amount: 100)
    # If any of these fail, all are rolled back
  end
end
```

## Choosing the adapter

`transaction :active_record` and `transaction adapter: :active_record` are equivalent. Passing both forms, an adapter that isn't a Symbol or String, or `adapter:` together with `transaction false` raises `ArgumentError`.

## Disabling transactions

To manage the transaction yourself or skip it for a read, set `transaction false`.

```ruby
class Order::Report < Dex::Operation
  transaction false

  def perform
    Report.generate(Date.today)
  end
end
```

## Interaction with error! and success!

`error!` rolls back the operation's writes. `success!` allows them to commit.

```ruby
class Order::Refund < Dex::Operation
  prop :order, _Ref(Order, lock: true)
  prop :customer, _Ref(Customer, lock: true)
  prop :amount, Integer

  def perform
    order.update!(refunded_amount: order.refunded_amount + amount)
    customer.update!(credit: customer.credit + amount)

    error!(:exceeds_total) if order.refunded_amount > order.total
    # Both updates are rolled back
  end
end
```

Inside an existing transaction, Dex uses a savepoint. If the inner operation calls `error!`, Dex rolls back its writes to the savepoint. The caller can handle the `Err` and commit its own changes.

## after_commit

Use `after_commit` for work that depends on a successful commit, such as sending a confirmation.

```ruby
class Employee::Onboard < Dex::Operation
  prop :email, String
  prop :name, String

  error :email_taken

  def perform
    error!(:email_taken) if Employee.exists?(email: email)

    employee = Employee.create!(name: name, email: email)

    after_commit { OnboardingMailer.with(employee: employee).deliver_later }
    after_commit { Analytics.track(:employee_onboarded, employee_id: employee.id) }

    employee
  end
end
```

Dex runs callbacks in registration order. If a callback raises, Dex runs the remaining callbacks, logs additional exceptions through `Dex.warn` and raises the first exception. The writes have already committed. Calling `error!` or `success!` from a commit callback raises `ArgumentError`.

On Rails 7.2 and later, Active Record defers callbacks until the outermost transaction commits. This includes nested operations and an operation with `transaction false` inside a caller's transaction. A rollback discards the callbacks. With transactions enabled on earlier Rails versions, registering a callback leads to `LoadError` when Dex tries to defer it.

Without an active transaction, Dex runs the callbacks when the outermost transaction layer finishes successfully. The result layer checks the operation's return type afterward.

## Mongoid

In Mongoid-only apps, the transaction adapter is `nil`. Dex still runs `after_commit` callbacks, but it doesn't start or commit a Mongoid transaction.

Call `Mongoid.transaction` inside `perform` for a multi-document transaction.

```ruby
class Order::Place < Dex::Operation
  transaction false

  def perform
    Mongoid.transaction do
      order = Order.create!(total: 100)
      LineItem.create!(order: order, product: "Widget")
    end
  end
end
```

## Inheritance

Subclasses inherit the transaction settings of their base class.

```ruby
class ReadOperation < Dex::Operation
  transaction false
end

class Employee::List < ReadOperation
  def perform
    Employee.all.to_a
  end
end
```
