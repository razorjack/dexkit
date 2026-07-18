# frozen_string_literal: true

require "test_helper"

class TestEventStore < Minitest::Test
  def test_no_persistence_without_config
    event_class = build_event do
      prop :n, Integer
    end

    build_handler do
      on event_class
      def perform
      end
    end

    # Should not raise even without event_store
    event_class.new(n: 1).publish
  end

  def test_persists_when_configured
    # The event class must be named: event_type comes from the class name,
    # and the mock expectation below requires a non-nil event_type.
    event_class = define_event("StoredTestEvent") do
      prop :n, Integer
    end

    build_handler do
      on event_class
      def perform
      end
    end

    store = Minitest::Mock.new
    store.expect :create!, nil do |attrs|
      attrs[:id] &&
        attrs[:trace_id] &&
        attrs[:actor_type] == "user" &&
        attrs[:actor_id] == "7" &&
        attrs[:trace].is_a?(Array) &&
        attrs[:event_type] &&
        attrs[:payload] &&
        attrs[:metadata]
    end

    Dex.configure { |c| c.event_store = store }

    Dex.with_actor({ type: :user, id: 7 }) do
      Dex::Trace.start do
        event_class.new(n: 42).publish
      end
    end
    assert_mock store
  ensure
    Dex.configure { |c| c.event_store = nil }
  end

  def test_persists_innermost_actor_under_nesting
    event_class = define_event("NestedActorStoredEvent") do
      prop :n, Integer
    end

    persisted = nil
    store = Object.new
    store.define_singleton_method(:create!) { |**attrs| persisted = attrs }

    Dex.configure { |c| c.event_store = store }

    Dex.with_actor({ type: :user, id: 1 }) do
      Dex.with_actor({ type: :admin, id: 2 }) do
        event_class.new(n: 1).publish
      end
    end

    assert_equal "admin", persisted[:actor_type]
    assert_equal "2", persisted[:actor_id]
  ensure
    Dex.configure { |c| c.event_store = nil }
  end

  def test_persistence_failure_does_not_halt_publish
    event_class = build_event do
      prop :n, Integer
    end

    received = []
    build_handler do
      on event_class
      define_method(:perform) { received << event }
    end

    broken_store = Object.new
    def broken_store.create!(**) = raise("db down")

    Dex.configure { |c| c.event_store = broken_store }

    assert_output(nil, /\[Dex\] Event: Failed to persist event: db down/) do
      event_class.new(n: 1).publish
    end
    assert_equal 1, received.size
  ensure
    Dex.configure { |c| c.event_store = nil }
  end
end
