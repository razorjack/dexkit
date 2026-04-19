# frozen_string_literal: true

require "test_helper"

class TestFuncInstrumentation < Minitest::Test
  include FuncHelpers

  def teardown
    Dex::Instrumentation.clear!
    super
  end

  def test_operation_events_fire_on_func_call
    events = []
    Dex::Instrumentation.subscribe(:operation_started, :operation_finished) do |name, payload|
      events << [name, payload]
    end

    func = build_func do
      prop :x, Integer
      def perform = x + 1
    end

    func.call(x: 5)

    assert_equal 2, events.length
    assert_equal :operation_started, events[0][0]
    assert_equal :operation_finished, events[1][0]
    assert_equal func, events[0][1][:class]
    assert_match(/^fn_/, events[0][1][:execution_id])
  end

  def test_operation_finished_carries_ok_for_func_success
    outcome = nil
    Dex::Instrumentation.subscribe(:operation_finished) { |_, p| outcome = p[:outcome] }

    func = build_func do
      def perform = 7
    end
    func.call

    assert_instance_of Dex::Ok, outcome
    assert_equal 7, outcome.value
  end

  def test_operation_finished_carries_err_for_func_declared_error
    outcome = nil
    Dex::Instrumentation.subscribe(:operation_finished) { |_, p| outcome = p[:outcome] }

    func = build_func do
      error :bad
      def perform = error!(:bad, "bang")
    end
    func.call

    assert_instance_of Dex::Err, outcome
    assert_equal :bad, outcome.code
  end
end
