# frozen_string_literal: true

require "test_helper"

class TestOperationInstrumentation < Minitest::Test
  include OperationHelpers

  def setup
    setup_test_database
  end

  def teardown
    Dex::Instrumentation.clear!
    super
  end

  def test_each_call_gets_a_fresh_execution_id
    ids = []
    Dex::Instrumentation.subscribe(:operation_finished) { |_, payload| ids << payload[:execution_id] }

    op = operation { 42 }.new
    op.call!
    op.call!

    assert_equal 2, ids.size
    refute_equal ids[0], ids[1]
  end

  def test_interested_reflects_subscriptions
    Dex::Instrumentation.clear!
    refute Dex::Instrumentation.interested?(:operation_started, :operation_finished)

    Dex::Instrumentation.subscribe(:operation_finished) { |_, _| }
    assert Dex::Instrumentation.interested?(:operation_started, :operation_finished)
    refute Dex::Instrumentation.interested?(:operation_started)

    Dex::Instrumentation.clear!
    Dex::Instrumentation.subscribe_all { |_, _| }
    assert Dex::Instrumentation.interested?(:anything)
  end

  def test_params_snapshot_skipped_without_subscribers
    Dex::Instrumentation.clear!

    # A value whose dup raises proves the deep-copy params snapshot is not
    # built when nobody is listening.
    trap_string = Class.new(String) { def dup = raise("params were copied") }.new("x")
    op = operation(params: { val: String }) { val }

    assert_equal "x", op.new(val: trap_string).call!
  end

  def test_operation_started_and_finished_fire_on_call
    events = []
    Dex::Instrumentation.subscribe(:operation_started, :operation_finished) do |name, payload|
      events << [name, payload]
    end

    op = operation { 42 }
    op.call

    assert_equal 2, events.length
    assert_equal :operation_started, events[0][0]
    assert_equal :operation_finished, events[1][0]
    assert_equal op, events[0][1][:class]
    assert_equal op, events[1][1][:class]
    assert_kind_of String, events[0][1][:execution_id]
    assert_equal events[0][1][:execution_id], events[1][1][:execution_id]
  end

  def test_operation_finished_payload_carries_ok_on_success
    outcome = nil
    Dex::Instrumentation.subscribe(:operation_finished) { |_, p| outcome = p[:outcome] }

    op = operation { 42 }
    op.call

    assert_instance_of Dex::Ok, outcome
    assert_equal 42, outcome.value
  end

  def test_operation_finished_payload_carries_err_on_declared_error
    outcome = nil
    Dex::Instrumentation.subscribe(:operation_finished) { |_, p| outcome = p[:outcome] }

    op = operation { error! :nope, "no" }
    op.call

    assert_instance_of Dex::Err, outcome
    assert_equal :nope, outcome.code
  end

  def test_operation_finished_payload_carries_raw_exception_when_uncaught
    outcome = nil
    Dex::Instrumentation.subscribe(:operation_finished) { |_, p| outcome = p[:outcome] }

    op = operation { raise "boom" }
    assert_raises(RuntimeError) { op.call }

    assert_kind_of RuntimeError, outcome
    assert_equal "boom", outcome.message
  end

  def test_duration_ms_is_positive_numeric
    duration = nil
    Dex::Instrumentation.subscribe(:operation_finished) { |_, p| duration = p[:duration_ms] }

    op = operation { 1 }
    op.call

    assert_kind_of Numeric, duration
    assert_operator duration, :>=, 0
  end

  def test_params_reach_started_payload
    params = nil
    Dex::Instrumentation.subscribe(:operation_started) { |_, p| params = p[:params] }

    op = operation(params: { name: String }) { name }
    op.call(name: "Alice")

    assert_equal({ name: "Alice" }, params)
  end

  def test_no_subscribers_means_no_failures
    op = operation { 1 }
    assert_equal 1, op.call.value
  end

  def test_operation_finished_fires_on_call_bang_that_raises
    outcome = nil
    Dex::Instrumentation.subscribe(:operation_finished) { |_, p| outcome = p[:outcome] }

    op = operation { error! :nope }
    assert_raises(Dex::Error) { op.call! }

    assert_instance_of Dex::Err, outcome
  end

  def test_operation_started_params_hash_is_frozen
    received = nil
    Dex::Instrumentation.subscribe(:operation_started) { |_, p| received = p[:params] }

    op = operation(params: { name: String }) { name }
    op.call(name: "Alice")

    assert received.frozen?, "params hash must be frozen to prevent mutation"
    assert_raises(FrozenError) { received[:new_key] = :boom }
  end

  def test_operation_started_params_values_are_duped
    observed_array = nil
    Dex::Instrumentation.subscribe(:operation_started) { |_, p| observed_array = p[:params][:items] }

    op = build_operation do
      prop :items, _Array(Integer)
      def perform = items
    end

    input = [1, 2, 3]
    op.call(items: input)

    assert_equal [1, 2, 3], observed_array
    refute_same input, observed_array,
      "array values in params must be duped so subscribers cannot mutate operation inputs"
  end

  def test_operation_started_params_are_deep_frozen
    observed = nil
    Dex::Instrumentation.subscribe(:operation_started) { |_, p| observed = p[:params][:items] }

    op = build_operation do
      prop :items, _Array(Hash)
      def perform = items
    end

    op.call(items: [{ "a" => 1 }, { "b" => 2 }])

    assert observed.frozen?
    assert observed.first.frozen?,
      "nested hashes in params must be frozen so subscribers cannot mutate them"
    assert_raises(FrozenError) { observed.first["new"] = 9 }
  end

  def test_operation_finished_skipped_when_started_subscriber_raises
    finished_fired = false
    Dex::Instrumentation.subscribe(:operation_started) { |_, _| raise "bad subscriber" }
    Dex::Instrumentation.subscribe(:operation_finished) { |_, _| finished_fired = true }

    op = operation { 42 }
    assert_raises(RuntimeError) { op.call }

    refute finished_fired,
      ":operation_finished must not fire when :operation_started aborts"
  end

  def test_instance_state_is_cleared_even_if_finished_subscriber_raises
    Dex::Instrumentation.subscribe(:operation_finished) { |_, _| raise "bad observer" }

    op = operation { 42 }
    instance = op.new
    assert_raises(RuntimeError) { instance.call }

    # State must be cleared so a second call on the same instance doesn't
    # inherit stale execution id / meta / ticketed flag.
    refute instance.instance_variable_defined?(:@_dex_meta) && instance.instance_variable_get(:@_dex_meta),
      "@_dex_meta must be reset after call even when finished subscriber raises"
    refute instance.instance_variable_get(:@_dex_ticketed),
      "@_dex_ticketed must be reset after call even when finished subscriber raises"
  end
end
