---
description: "Dex::Operation callbacks run before, after or around perform. Check which callbacks run when an operation stops early."
---

# Callbacks

Use callbacks to share setup or cleanup across operations. By default they run inside the operation's transaction. Use [`after_commit`](/operation/transactions#after-commit) for work that must wait until the transaction commits.

## before

A `before` callback runs before `perform` and can prepare data for the operation.

```ruby
class Order::Place < Dex::Operation
  prop :customer, _Ref(Customer)
  prop :product, _Ref(Product)
  prop :quantity, _Integer(1..)

  before :snapshot_pricing

  def perform
    Order.create!(
      customer: customer, product: product, quantity: quantity,
      unit_price: @unit_price, total: @total
    )
  end

  private

  def snapshot_pricing
    @unit_price = product.current_price
    @total = @unit_price * quantity
  end
end
```

If `before` calls `error!`, Dex skips `perform` and the `after` callbacks.

## after

An `after` callback runs when `perform` returns normally or calls `success!`. An error skips it.

```ruby
class Employee::Onboard < Dex::Operation
  prop :email, String

  after :send_onboarding_email

  def perform
    Employee.create!(email: email)
  end

  private

  def send_onboarding_email
    OnboardingMailer.deliver_later(email: email)
  end
end
```

## around

An `around` callback receives a continuation. Call it to run the `before` callbacks, `perform` and the `after` callbacks.

```ruby
class Product::Import < Dex::Operation
  around :with_timing

  def perform
    # heavy work
  end

  private

  def with_timing
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = yield
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
    Rails.logger.info "Product::Import took #{elapsed.round(2)}s"
    result
  end
end
```

## Callback forms

Provide a method name as a symbol, a callable or a block. Passing a symbol or callable together with a block raises `ArgumentError`.

```ruby
class Order::Process < Dex::Operation
  # Symbol – calls the named method
  before :lock_pricing

  # Block – executed via instance_exec (has access to props, error!, etc.)
  before { @submitted_at = Time.current }

  # Lambda – for around, receives a continuation
  around ->(cont) {
    Rails.logger.tagged("Order::Process") { cont.call }
  }

  # ...
end
```

## Execution order

Dex runs callbacks of the same kind in declaration order.

```ruby
class Order::Place < Dex::Operation
  before :first
  before :second
  before :third

  # Runs: first → second → third → perform
end
```

The combined callbacks run in this order.

```
around do
  before callbacks (in order)
  perform
  after callbacks (in order)
end
```

## Inheritance

Parent callbacks run before callbacks added by a subclass.

```ruby
class Operation < Dex::Operation
  before { Rails.logger.info "Base before" }
end

class Order::Place < Operation
  before { Rails.logger.info "Child before" }

  def perform
    # Runs: "Base before" → "Child before" → perform
  end
end
```

## Interaction with error! and success!

- `error!` in a `before` callback prevents `perform` and `after` from running
- `error!` in `perform` prevents `after` from running
- `success!` in `perform` still runs `after` callbacks (the operation succeeded)
- `error!` inside the transaction rolls back its writes.
