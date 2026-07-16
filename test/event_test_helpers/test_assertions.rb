# frozen_string_literal: true

require "test_helper"
require "dex/event/test_helpers"

class TestEventAssertions < Minitest::Test
  include Dex::Event::TestHelpers

  def test_assert_event_published
    event_class = build_event do
      prop :order_id, Integer
      prop :total, Float
    end

    capture_events do
      event_class.new(order_id: 1, total: 99.99).publish
      assert_event_published(event_class)
      assert_event_published(event_class, order_id: 1)
      assert_event_published(event_class, total: 99.99)
      assert_event_published(event_class, order_id: 1, total: 99.99)
    end
  end

  def test_assert_event_published_failures
    event_class = build_event do
      prop :n, Integer
    end

    capture_events do
      err = assert_raises(Minitest::Assertion) { assert_event_published(event_class) }
      assert_match(/no events were published/, err.message)

      event_class.new(n: 1).publish
      err = assert_raises(Minitest::Assertion) { assert_event_published(event_class, n: 999) }
      assert_match(/only found/, err.message)
    end
  end

  def test_refute_event_published
    event_a = build_event do
      prop :a, Integer
    end

    event_b = build_event do
      prop :b, Integer
    end

    capture_events do
      refute_event_published
      event_a.new(a: 1).publish
      refute_event_published(event_b)
    end
  end

  def test_refute_event_published_rejects_props_without_class
    filters = { order_id: 1 }

    err = assert_raises(ArgumentError) do
      refute_event_published(**filters)
    end
    # Hash#inspect renders symbol keys differently before Ruby 3.4.
    assert_includes err.message, "prop filters #{filters.inspect} without an event class"
  end

  def test_refute_event_published_fails_when_published
    event_class = build_event do
      prop :n, Integer
    end

    capture_events do
      event_class.new(n: 1).publish
      assert_raises(Minitest::Assertion) do
        refute_event_published
      end
    end
  end

  def test_assert_event_count
    event_class = build_event do
      prop :n, Integer
    end

    capture_events do
      event_class.new(n: 1).publish
      event_class.new(n: 2).publish
      assert_event_count(event_class, 2)
    end
  end

  def test_capture_respects_suppression
    event_class = build_event do
      prop :n, Integer
    end

    capture_events do
      Dex::Event.suppress(event_class) do
        event_class.new(n: 1).publish
      end
      refute_event_published
    end
  end

  def test_outside_capture_forces_sync
    event_class = build_event do
      prop :n, Integer
    end

    received = []
    build_handler do
      on event_class
      define_method(:perform) { received << event }
    end

    event_class.new(n: 1).publish
    assert_equal 1, received.size
  end

  def test_nested_capture_events
    event_class = build_event do
      prop :n, Integer
    end

    capture_events do
      event_class.new(n: 1).publish

      capture_events do
        event_class.new(n: 2).publish
      end

      event_class.new(n: 3).publish
      assert_event_count(event_class, 3)
    end
  end

  def test_assert_publishes
    event_class = build_event do
      prop :order_id, Integer
    end

    assert_publishes(event_class, order_id: 1) do
      event_class.new(order_id: 1).publish
    end
  end

  def test_assert_publishes_fails_when_no_events
    event_class = build_event do
      prop :n, Integer
    end

    err = assert_raises(Minitest::Assertion) do
      assert_publishes(event_class) { "nothing" }
    end
    assert_match(/no events were published in the block/, err.message)
  end

  def test_assert_publishes_fails_when_wrong_event
    event_a = build_event do
      prop :a, Integer
    end

    event_b = build_event do
      prop :b, Integer
    end

    err = assert_raises(Minitest::Assertion) do
      assert_publishes(event_a) do
        event_b.new(b: 1).publish
      end
    end
    assert_match(/only found/, err.message)
  end

  def test_assert_publishes_scopes_to_block
    event_a = build_event do
      prop :a, Integer
    end

    event_b = build_event do
      prop :b, Integer
    end

    # Publish event_a before the block
    capture_events { event_a.new(a: 1).publish }

    # assert_publishes should only find events from its own block
    err = assert_raises(Minitest::Assertion) do
      assert_publishes(event_b) { "nothing" }
    end
    assert_match(/no events were published in the block/, err.message)
  end

  def test_multiple_event_types
    event_a = build_event do
      prop :a, Integer
    end

    event_b = build_event do
      prop :b, Integer
    end

    capture_events do
      event_a.new(a: 1).publish
      event_b.new(b: 2).publish

      assert_event_published(event_a, a: 1)
      assert_event_published(event_b, b: 2)
      assert_event_count(event_a, 1)
      assert_event_count(event_b, 1)
    end
  end
end
