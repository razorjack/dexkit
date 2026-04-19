# frozen_string_literal: true

require "test_helper"

class TestEventInstrumentation < Minitest::Test
  include EventHelpers

  def teardown
    Dex::Instrumentation.clear!
    super
  end

  def test_event_published_fires_on_publish
    event_class = define_event("LoginChanged") do
      prop :user_id, Integer
    end

    received = []
    Dex::Instrumentation.subscribe(:event_published) { |name, payload| received << [name, payload] }

    event_class.publish(user_id: 42)

    assert_equal 1, received.length
    assert_equal :event_published, received[0][0]
    assert_kind_of event_class, received[0][1][:event]
    assert_kind_of String, received[0][1][:trace_id]
  end

  def test_handler_started_and_finished_fire
    event_class = define_event("LoginChanged2") do
      prop :user_id, Integer
    end

    handler_class = define_handler("UpdateBilling") do
      on Object.const_get("LoginChanged2")
      def perform = :done
    end

    events = []
    Dex::Instrumentation.subscribe(:handler_started, :handler_finished) do |name, payload|
      events << [name, payload]
    end

    event_class.publish(user_id: 42)

    assert_equal 2, events.length
    assert_equal :handler_started, events[0][0]
    assert_equal :handler_finished, events[1][0]
    assert_equal handler_class, events[0][1][:class]
    assert_equal event_class, events[0][1][:event_class]
    assert_kind_of String, events[0][1][:event_id]
    assert_equal events[0][1][:execution_id], events[1][1][:execution_id]
    assert_match(/^hd_/, events[0][1][:execution_id])
  end

  def test_handler_finished_outcome_is_ok_on_success
    event_class = define_event("LoginChanged3") do
      prop :user_id, Integer
    end

    define_handler("UpdateBilling3") do
      on Object.const_get("LoginChanged3")
      def perform = :done
    end

    outcome = nil
    Dex::Instrumentation.subscribe(:handler_finished) { |_, p| outcome = p[:outcome] }

    event_class.publish(user_id: 1)

    assert_instance_of Dex::Ok, outcome
    assert_equal :done, outcome.value
  end

  def test_handler_finished_outcome_is_err_on_dex_error
    event_class = define_event("LoginChanged4") do
      prop :user_id, Integer
    end

    define_handler("UpdateBilling4") do
      on Object.const_get("LoginChanged4")
      def perform = raise(Dex::Error.new(:boom, "bang"))
    end

    outcome = nil
    Dex::Instrumentation.subscribe(:handler_finished) { |_, p| outcome = p[:outcome] }

    assert_raises(Dex::Error) { event_class.publish(user_id: 1) }

    assert_instance_of Dex::Err, outcome
    assert_equal :boom, outcome.code
  end

  def test_handler_finished_outcome_is_raw_exception_on_uncaught_error
    event_class = define_event("LoginChanged5") do
      prop :user_id, Integer
    end

    define_handler("UpdateBilling5") do
      on Object.const_get("LoginChanged5")
      def perform = raise("boom")
    end

    outcome = nil
    Dex::Instrumentation.subscribe(:handler_finished) { |_, p| outcome = p[:outcome] }

    assert_raises(RuntimeError) { event_class.publish(user_id: 1) }

    assert_kind_of RuntimeError, outcome
  end

  def test_duration_ms_is_positive_numeric_for_handlers
    event_class = define_event("LoginChanged6") do
      prop :user_id, Integer
    end

    define_handler("UpdateBilling6") do
      on Object.const_get("LoginChanged6")
      def perform = :done
    end

    duration = nil
    Dex::Instrumentation.subscribe(:handler_finished) { |_, p| duration = p[:duration_ms] }

    event_class.publish(user_id: 1)

    assert_kind_of Numeric, duration
    assert_operator duration, :>=, 0
  end

  def test_no_subscribers_is_noop
    event_class = define_event("LoginChanged7") do
      prop :user_id, Integer
    end

    # Smoke test: must not raise without subscribers.
    event_class.publish(user_id: 1)
    assert true
  end

  def test_handler_runs_do_not_emit_operation_lifecycle_events
    event_class = define_event("LoginChanged8") do
      prop :user_id, Integer
    end

    define_handler("UpdateBilling8") do
      on Object.const_get("LoginChanged8")
      def perform = :done
    end

    op_events = []
    Dex::Instrumentation.subscribe(:operation_started, :operation_finished) do |name, payload|
      op_events << [name, payload[:class]]
    end

    event_class.publish(user_id: 1)

    assert_empty op_events,
      "handler runs must not emit :operation_* (got #{op_events.inspect})"
  end

  def test_handler_finished_skipped_when_started_subscriber_raises
    event_class = define_event("LoginChanged9") do
      prop :user_id, Integer
    end

    define_handler("UpdateBilling9") do
      on Object.const_get("LoginChanged9")
      def perform = :done
    end

    finished_fired = false
    Dex::Instrumentation.subscribe(:handler_started) { |_, _| raise "bad subscriber" }
    Dex::Instrumentation.subscribe(:handler_finished) { |_, _| finished_fired = true }

    assert_raises(RuntimeError) { event_class.publish(user_id: 1) }

    refute finished_fired,
      ":handler_finished must not fire when :handler_started aborts"
  end
end
