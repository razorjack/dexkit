# frozen_string_literal: true

require "test_helper"

class TestEventHandlerMode < Minitest::Test
  include ActiveJob::TestHelper

  def teardown
    Dex.configuration.event_handler_mode = :inline
    super
  end

  def test_default_mode_is_inline
    handler = build_handler { def perform = nil }
    assert_equal :inline, handler._event_handler_mode
  end

  def test_explicit_inline_declaration
    handler = build_handler do
      mode :inline
      def perform = nil
    end
    assert_equal :inline, handler._event_handler_mode
  end

  def test_explicit_async_declaration
    handler = build_handler do
      mode :async
      def perform = nil
    end
    assert_equal :async, handler._event_handler_mode
  end

  def test_rejects_unknown_mode
    err = assert_raises(ArgumentError) do
      build_handler { mode :bogus }
    end
    assert_match(/mode must be one of \[:inline, :async\], got :bogus/, err.message)
  end

  def test_inherits_mode_from_parent
    parent = build_handler { mode :async }
    child = Class.new(parent)
    assert_equal :async, child._event_handler_mode
  end

  def test_child_overrides_parent_mode
    parent = build_handler { mode :async }
    child = Class.new(parent) { mode :inline }
    assert_equal :inline, child._event_handler_mode
    assert_equal :async, parent._event_handler_mode
  end

  def test_configuration_fallback
    Dex.configuration.event_handler_mode = :async

    handler = build_handler { def perform = nil }
    assert_equal :async, handler._event_handler_mode
  end

  def test_configuration_validates_value
    err = assert_raises(ArgumentError) do
      Dex.configuration.event_handler_mode = :bogus
    end
    assert_match(/event_handler_mode must be one of/, err.message)
  end

  def test_inline_handler_runs_in_publishers_call_stack
    event_class = build_event { prop :n, Integer }
    caller_thread = Thread.current
    handler_thread = nil

    build_handler do
      on event_class
      mode :inline
      define_method(:perform) { handler_thread = Thread.current }
    end

    event_class.new(n: 1).publish
    assert_equal caller_thread, handler_thread
  end

  def test_async_handler_enqueues_instead_of_running_inline
    define_event(:TestModeAsyncEvent) { prop :n, Integer }
    ran = false

    define_handler(:TestModeAsyncHandler) do
      on TestModeAsyncEvent
      mode :async
      define_method(:perform) { ran = true }
    end

    assert_enqueued_with(job: Dex::Event::Processor) do
      TestModeAsyncEvent.new(n: 1).publish
    end
    refute ran, "async handler must not run inline"
  end

  def test_fan_out_mixed_modes
    define_event(:TestModeMixedEvent) { prop :n, Integer }
    inline_ran = false

    define_handler(:TestModeMixedInlineHandler) do
      on TestModeMixedEvent
      mode :inline
      define_method(:perform) { inline_ran = true }
    end

    define_handler(:TestModeMixedAsyncHandler) do
      on TestModeMixedEvent
      mode :async
      define_method(:perform) { nil }
    end

    assert_enqueued_jobs(1, only: Dex::Event::Processor) do
      TestModeMixedEvent.new(n: 1).publish
    end
    assert inline_ran, "inline handler must run inline"
  end

  def test_retries_on_inline_handler_raises
    err = assert_raises(ArgumentError) do
      build_handler do
        mode :inline
        retries 3
        def perform = nil
      end
    end
    assert_match(/inline.*retries|retries.*inline/i, err.message)
  end

  def test_inline_after_retries_raises
    err = assert_raises(ArgumentError) do
      build_handler do
        retries 3
        mode :inline
        def perform = nil
      end
    end
    assert_match(/inline.*retries|retries.*inline/i, err.message)
  end

  def test_retries_with_async_ok
    handler = build_handler do
      mode :async
      retries 3
      def perform = nil
    end
    assert_equal :async, handler._event_handler_mode
    assert_equal 3, handler._event_handler_retry_config[:count]
  end

  def test_last_declaration_wins
    handler = build_handler do
      mode :async
      mode :inline
      def perform = nil
    end
    assert_equal :inline, handler._event_handler_mode

    handler = build_handler do
      mode :inline
      mode :async
      def perform = nil
    end
    assert_equal :async, handler._event_handler_mode
  end

  def test_inherited_retries_survive_when_child_keeps_async
    parent = build_handler do
      mode :async
      retries 3
    end

    child = Class.new(parent)
    assert_equal :async, child._event_handler_mode
    assert_equal 3, child._event_handler_retry_config[:count]
  end

  def test_to_h_includes_mode
    handler = build_handler do
      mode :async
      def perform = nil
    end
    assert_equal :async, handler.to_h[:mode]

    handler = build_handler do
      mode :inline
      def perform = nil
    end
    assert_equal :inline, handler.to_h[:mode]
  end

  def test_retry_config_nil_when_child_overrides_to_inline
    parent = build_handler do
      mode :async
      retries 3
    end
    child = Class.new(parent) { mode :inline }

    assert_equal :inline, child._event_handler_mode
    assert_nil child._event_handler_retry_config
    refute child.to_h.key?(:retries)
    assert_equal 3, parent._event_handler_retry_config[:count]
  end

  def test_async_enqueued_even_if_inline_handler_raises
    define_event(:TestCrashEvent) { prop :n, Integer }

    define_handler(:TestCrashAsyncHandler) do
      on TestCrashEvent
      mode :async
      define_method(:perform) { nil }
    end

    define_handler(:TestCrashInlineHandler) do
      on TestCrashEvent
      mode :inline
      define_method(:perform) { raise "boom" }
    end

    assert_enqueued_with(job: Dex::Event::Processor) do
      assert_raises(RuntimeError) do
        TestCrashEvent.new(n: 1).publish
      end
    end
  end

  def test_anonymous_async_handler_fails_fast_at_publish
    define_event(:AnonAsyncEvent) { prop :n, Integer }

    build_handler do
      on AnonAsyncEvent
      mode :async
      def perform = nil
    end

    err = assert_raises(ArgumentError) { AnonAsyncEvent.new(n: 1).publish }
    assert_match(/anonymous handler class/, err.message)
    assert_match(/assign the handler to a constant/, err.message)
  end

  def test_anonymous_event_class_fails_fast_at_async_publish
    event_class = build_event { prop :n, Integer }

    define_handler(:AnonEventAsyncHandler) do
      on event_class
      mode :async
      def perform = nil
    end

    err = assert_raises(ArgumentError) { event_class.new(n: 1).publish }
    assert_match(/anonymous event class/, err.message)
  end

  def test_configuration_setter_accepts_async_when_active_job_loaded
    Dex.configuration.event_handler_mode = :async
    assert_equal :async, Dex.configuration.event_handler_mode
  end
end
