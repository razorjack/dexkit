# frozen_string_literal: true

require "test_helper"

class TestEventHandler < Minitest::Test
  def test_on_registers_subscription
    event_class = build_event do
      prop :name, String
    end

    handler = build_handler do
      on event_class
      def perform
      end
    end

    subs = Dex::Event::Bus.subscribers_for(event_class)
    assert_includes subs, handler
  end

  def test_on_multiple_events
    event_a = build_event do
      prop :a, Integer
    end

    event_b = build_event do
      prop :b, Integer
    end

    handler = build_handler do
      on event_a, event_b
      def perform
      end
    end

    assert_includes Dex::Event::Bus.subscribers_for(event_a), handler
    assert_includes Dex::Event::Bus.subscribers_for(event_b), handler
  end

  def test_on_requires_at_least_one_event_class
    err = assert_raises(ArgumentError) { build_handler { on } }
    assert_match(/on requires at least one event class/, err.message)
  end

  def test_duplicate_on_is_idempotent
    event_class = build_event { prop :n, Integer }

    handler = build_handler do
      on event_class
      on event_class
      def perform
      end
    end

    assert_equal [event_class], handler.handled_events
    assert_equal 1, Dex::Event::Bus.subscribers_for(event_class).count { |s| s == handler }
  end

  def test_on_validates_arguments
    assert_raises(ArgumentError) do
      build_handler do
        on String
      end
    end

    err = assert_raises(ArgumentError) do
      build_handler do
        on :not_a_class
      end
    end
    assert_match(/not a Dex::Event subclass/, err.message)
  end

  def test_perform_required
    handler = build_handler
    instance = handler.new

    assert_raises(NotImplementedError) { instance.send(:perform) }
  end

  def test_perform_is_private
    handler = build_handler do
      def perform
      end
    end

    refute handler.public_method_defined?(:perform)
    assert handler.private_method_defined?(:perform)
  end

  def test_event_accessor
    event_class = build_event do
      prop :name, String
    end

    received_event = nil
    build_handler do
      on event_class
      define_method(:perform) { received_event = event }
    end

    event_class.new(name: "hello").publish
    assert_equal "hello", received_event.name
  end

  def test_retries_validation
    assert_raises(ArgumentError) { build_handler { retries 0 } }
    assert_raises(ArgumentError) { build_handler { retries(-1) } }
    assert_raises(ArgumentError) { build_handler { retries "three" } }
    assert_raises(ArgumentError) { build_handler { retries 3, wait: "invalid" } }

    err = assert_raises(ArgumentError) { build_handler { retries 3, watt: 10 } }
    assert_match(/unknown retries option\(s\): :watt. Known: :wait/, err.message)
  end

  def test_retries_configuration
    # Stores config
    handler = build_handler do
      mode :async
      retries 3, wait: 5
    end
    config = handler._event_handler_retry_config
    assert_equal 3, config[:count]
    assert_equal 5, config[:wait]

    # Inherits from parent
    child = Class.new(handler)
    assert_equal 3, child._event_handler_retry_config[:count]

    # Proc wait
    handler_proc = build_handler do
      mode :async
      retries 5, wait: ->(attempt) { attempt * 2 }
    end
    config_proc = handler_proc._event_handler_retry_config
    assert_equal 5, config_proc[:count]
    assert_instance_of Proc, config_proc[:wait]
  end
end
