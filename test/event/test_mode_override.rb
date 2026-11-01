# frozen_string_literal: true

require "test_helper"

class TestEventModeOverride < Minitest::Test
  include ActiveJob::TestHelper

  def test_current_is_nil_by_default
    assert_nil Dex::Event::ModeOverride.current
  end

  def test_with_handler_mode_inline_forces_async_handlers_to_run_inline
    define_event(:OverrideForceInlineEvent) { prop :n, Integer }
    received = []

    define_handler(:OverrideForceInlineHandler) do
      on OverrideForceInlineEvent
      mode :async
      define_method(:perform) { received << event.n }
    end

    Dex::Event.with_handler_mode(:inline) do
      OverrideForceInlineEvent.new(n: 1).publish
    end

    assert_equal [1], received
    assert_equal 0, ActiveJob::Base.queue_adapter.enqueued_jobs.size
  end

  def test_with_handler_mode_async_forces_inline_handlers_to_enqueue
    define_event(:OverrideForceAsyncEvent) { prop :n, Integer }
    ran_inline = false

    define_handler(:OverrideForceAsyncHandler) do
      on OverrideForceAsyncEvent
      mode :inline
      define_method(:perform) { ran_inline = true }
    end

    assert_enqueued_with(job: Dex::Event::Processor) do
      Dex::Event.with_handler_mode(:async) do
        OverrideForceAsyncEvent.new(n: 1).publish
      end
    end
    refute ran_inline
  end

  def test_mixed_modes_all_unified_under_override
    define_event(:OverrideMixedEvent) { prop :n, Integer }
    received = []

    define_handler(:OverrideMixedInlineHandler) do
      on OverrideMixedEvent
      mode :inline
      define_method(:perform) { received << :inline }
    end

    define_handler(:OverrideMixedAsyncHandler) do
      on OverrideMixedEvent
      mode :async
      define_method(:perform) { received << :async }
    end

    Dex::Event.with_handler_mode(:inline) do
      OverrideMixedEvent.new(n: 1).publish
    end

    assert_equal 0, ActiveJob::Base.queue_adapter.enqueued_jobs.size
    assert_includes received, :inline
    assert_includes received, :async
  end

  def test_restores_previous_value_on_block_exit
    Dex::Event.with_handler_mode(:inline) do
      assert_equal :inline, Dex::Event::ModeOverride.current
    end
    assert_nil Dex::Event::ModeOverride.current
  end

  def test_restores_previous_value_on_exception
    assert_raises(RuntimeError) do
      Dex::Event.with_handler_mode(:inline) do
        raise "boom"
      end
    end
    assert_nil Dex::Event::ModeOverride.current
  end

  def test_rejected_nested_override_keeps_the_outer_override
    Dex::Event.with_handler_mode(:inline) do
      assert_raises(ArgumentError) { Dex::Event.with_handler_mode(:sometimes) { nil } }
      assert_equal :inline, Dex::Event::ModeOverride.current
    end
  end

  def test_nested_override_inner_wins_then_restores
    Dex::Event.with_handler_mode(:inline) do
      assert_equal :inline, Dex::Event::ModeOverride.current
      Dex::Event.with_handler_mode(:async) do
        assert_equal :async, Dex::Event::ModeOverride.current
      end
      assert_equal :inline, Dex::Event::ModeOverride.current
    end
  end

  def test_rejects_invalid_mode
    err = assert_raises(ArgumentError) do
      Dex::Event.with_handler_mode(:bogus) { nil }
    end
    assert_match(/must be one of/, err.message)
  end

  def test_requires_block
    assert_raises(ArgumentError) { Dex::Event.with_handler_mode(:inline) }
  end

  def test_suppression_wins_over_override
    define_event(:OverrideSuppressedEvent) { prop :n, Integer }
    received = []

    define_handler(:OverrideSuppressedHandler) do
      on OverrideSuppressedEvent
      mode :async
      define_method(:perform) { received << event }
    end

    Dex::Event.with_handler_mode(:inline) do
      Dex::Event.suppress do
        OverrideSuppressedEvent.new(n: 1).publish
      end
    end

    assert_empty received
  end
end
