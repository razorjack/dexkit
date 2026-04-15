---
description: Dex::Event test helpers — capture published events, assert on payloads, and test handlers in isolation with a fake bus.
---

# Testing Events

## Setup

```ruby
# test/test_helper.rb
require "dex/event/test_helpers"

class Minitest::Test
  include Dex::Event::TestHelpers
end
```

::: tip
If you use both operations and events, `require "dex/test_helpers"` and `include Dex::TestHelpers` gives you everything in one shot. See [Installation](/guide/installation#test-setup) for details.
:::

## Capturing events

Capture published events without dispatching handlers:

```ruby
def test_publishes_order_placed
  capture_events do
    Order::Placed.publish(order_id: 1, total: 99.99)

    assert_event_published(Order::Placed)
    assert_event_published(Order::Placed, order_id: 1)
    refute_event_published(Order::Cancelled)
  end
end
```

Outside `capture_events`, events dispatch to subscribers using each handler's declared mode.

## Assertions

### Published events

```ruby
assert_event_published(Order::Placed)              # at least one
assert_event_published(Order::Placed, order_id: 1) # with matching props
refute_event_published                              # nothing at all
refute_event_published(Order::Cancelled)            # specific class
```

### Count

```ruby
assert_event_count(Order::Placed, 2)
```

### Inline capture with `assert_publishes`

When you just want to verify a block publishes a specific event:

```ruby
assert_publishes(Order::Placed, order_id: 1) do
  Order::Place.new(item_id: 1).call
end
```

Combines `capture_events` and `assert_event_published` into one call. Only events published inside the block are checked.

## Suppression in tests

Suppress events when testing code that publishes as a side effect:

```ruby
def test_creates_order_without_events
  Dex::Event.suppress do
    order = Order::Place.new(item_id: 1).call!
    assert order.persisted?
  end
end
```

## Complete example

```ruby
class Order::PlaceTest < Minitest::Test
  include Dex::Event::TestHelpers

  def test_publishes_order_placed
    capture_events do
      order = Order::Place.new(item_id: 1, quantity: 2).call!

      assert_event_published(Order::Placed, order_id: order.id)
      assert_event_count(Order::Placed, 1)
      refute_event_published(Order::Cancelled)
    end
  end

  def test_placing_order_publishes_event
    assert_publishes(Order::Placed) do
      Order::Place.new(item_id: 1, quantity: 2).call
    end
  end
end
```
