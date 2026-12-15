---
description: "Dex::Operation example uses a database advisory lock to prevent overlapping calls for the same resource and report timeouts."
---

# Advisory Locking

To keep two workers from capturing the same payment concurrently, acquire a database advisory lock using the payment ID. Workers using different keys can proceed independently. A later call can still repeat the work. To reuse a saved result, see [Idempotency](./idempotency).

## The layer

Add the [`with_advisory_lock`](https://github.com/ClosureTree/with_advisory_lock) gem to your Gemfile.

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

Add the layer to a shared base class or an individual operation.

<!-- recipe: base -->
```ruby
class Operation < Dex::Operation
  use Layers::AdvisoryLock, before: :transaction
end
```

Declare `:lock_timeout` so callers can find the error in the operation contract.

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

Choose how to derive the key.

<!-- example: Alternative lock keys -->
```ruby
advisory_lock { "order:#{order_id}" }  # dynamic, has access to props
advisory_lock "nightly-payroll"        # static string
advisory_lock :compute_lock_key        # calls an instance method
advisory_lock                          # class name
advisory_lock "import", timeout: 10    # wait up to 10s then raise
```

## Pipeline position

Place the lock before the transaction so the database doesn't hold a transaction open while the caller waits.

<!-- example: Placement shown in the base above -->
```ruby
use Layers::AdvisoryLock, before: :transaction
```

Without an explicit position, the layer runs just before `perform`, inside the transaction.

## Error handling

On timeout, `call` returns `Err(code: :lock_timeout)`. `call!` raises `Dex::Error` with that code.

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

## Other locking options

- **Re-entrant locks** – nested calls with the same key reuse the lock.
- **Transaction-scoped locks** – move `use Layers::AdvisoryLock, after: :transaction` if you explicitly want the lock held only for the transaction's duration. Most callers don't want this.
- **Telemetry** – wrap `next_step.call` in `ActiveSupport::Notifications.instrument("operation.lock", key: key)` for observability.
