---
description: Dex::Operation recipe – add advisory locking via the with_advisory_lock gem. Serialize concurrent calls with database-backed locks.
---

# Advisory Locking

## What it does

Wraps an operation in a database advisory lock so only one instance with the same key can run at a time. Other callers wait until the lock releases, or return an error with code `:lock_timeout` if you set a `:timeout`.

This used to ship as a built-in layer. It was pulled out because it's a thin wrapper around an external gem – short enough to drop into your app and own directly.

## When to reach for it

- Serializing writes that can't overlap – payment capture, daily report generation, cron-triggered sync jobs.
- Protecting an external system that doesn't tolerate concurrent calls – a fragile vendor API, a filesystem export, a third-party webhook replay.
- Per-resource mutual exclusion – one lock per order ID, one lock per customer.

## The layer

Requires the [`with_advisory_lock`](https://github.com/ClosureTree/with_advisory_lock) gem:

<!-- example: Gemfile dependency -->
```ruby
# Gemfile
gem "with_advisory_lock", "~> 5.3"
```

<!-- recipe: layer -->
```ruby
# app/lib/layers/advisory_lock.rb
module Layers
  class AdvisoryLock < Dex::Layer
    module DSL
      def advisory_lock(key = nil, timeout: nil, &block)
        lock_key = block || key
        set(:lock, enabled: true, key: lock_key, timeout: timeout)
      end
    end

    def call(ctx, &next_step)
      settings = ctx.operation.class.settings_for(:lock)
      return next_step.call unless settings[:enabled]

      options = settings[:timeout] ? { timeout_seconds: settings[:timeout] } : {}

      ActiveRecord::Base.with_advisory_lock!(
        resolve_key(ctx, settings[:key]), **options, &next_step
      )
    rescue WithAdvisoryLock::FailedToAcquireLock => e
      raise Dex::Error.new(:lock_timeout, "Could not acquire advisory lock: #{e.message}")
    end

    private

    def resolve_key(ctx, key)
      case key
      when String then key
      when Symbol then ctx.operation.send(key)
      when Proc   then ctx.operation.instance_exec(&key)
      when nil    then ctx.operation.class.name
      end
    end
  end
end
```

## DSL usage

Wire the layer onto a shared base class, or individual operations:

<!-- recipe: base -->
```ruby
class Operation < Dex::Operation
  use Layers::AdvisoryLock, before: :transaction
end
```

Declare the `:lock_timeout` error code on any operation that uses the DSL so the contract stays honest:

<!-- recipe: operation -->
```ruby
class Order::Fulfill < Operation
  prop :order_id, Integer

  error :lock_timeout

  advisory_lock(timeout: 5) { "order:#{order_id}" }

  def perform
    WarehouseApi.ship(order_id)
  end
end
```

Lock key forms:

<!-- example: Alternative lock keys -->
```ruby
advisory_lock { "order:#{order_id}" }  # dynamic, has access to props
advisory_lock "nightly-payroll"        # static string
advisory_lock :compute_lock_key        # calls an instance method
advisory_lock                          # class name
advisory_lock "import", timeout: 10    # wait up to 10s then raise
```

## Pipeline position

The lock must acquire **before** the transaction opens, otherwise you're holding a DB transaction open while waiting on a lock. Wire it with `before: :transaction`:

<!-- example: Placement shown in the base above -->
```ruby
use Layers::AdvisoryLock, before: :transaction
```

Omitting this puts the layer at the innermost position (after the transaction opens), which defeats the purpose.

## Error handling

On timeout the layer raises `Dex::Error(code: :lock_timeout)`. Under `.call` it becomes `Err(code: :lock_timeout)`:

<!-- example: Controller flash messages -->
```ruby
include Dex::Match

case Order::Fulfill.new(order_id: 7).call
in Ok[_shipment]
  flash[:notice] = "Shipped."
in Err(code: :lock_timeout)
  flash[:alert] = "Another fulfillment is in progress."
end
```

## Testing

Run this test against PostgreSQL with at least two connections in the pool. The second thread tries to acquire a lock already held by the first connection. A zero timeout makes the result deterministic.

<!-- recipe: test -->
```ruby
require "test_helper"

class LockTest < Minitest::Test
  class Ship < Operation
    prop :order_id, Integer
    error :lock_timeout
    advisory_lock(timeout: 0) { "order:#{order_id}" }

    def perform
      ActiveRecord::Base.current_advisory_lock
    end
  end

  def test_holds_the_lock_only_during_execution
    assert_equal "order:7", Ship.call!(order_id: 7)
    refute ActiveRecord::Base.advisory_lock_exists?("order:7")
  end

  def test_contested_key_returns_an_error
    ActiveRecord::Base.with_advisory_lock!("order:7") do
      result = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Ship.call(order_id: 7)
        end
      end.value
      assert_equal :lock_timeout, result.code
    end
  end
end
```

## Variations

- **Re-entrant locks** – `with_advisory_lock` supports nesting; nested calls with the same key are no-ops.
- **Transaction-scoped locks** – move `use Layers::AdvisoryLock, after: :transaction` if you explicitly want the lock held only for the transaction's duration. Most callers don't want this.
- **Telemetry** – wrap `next_step.call` in `ActiveSupport::Notifications.instrument("operation.lock", key: key)` for observability.
