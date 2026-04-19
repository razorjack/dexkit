# frozen_string_literal: true

require "test_helper"

class TestFuncCallSerialized < Minitest::Test
  include FuncHelpers

  def test_string_keyed_hash_executes_and_returns_ok
    func = build_func do
      prop :x, Integer
      def perform = x * 2
    end

    result = func.call_serialized("x" => 5)
    assert_instance_of Dex::Ok, result
    assert_equal 10, result.value
  end

  def test_symbol_keyed_hash_also_works
    func = build_func do
      prop :x, Integer
      def perform = x
    end

    result = func.call_serialized(x: 3)
    assert_equal 3, result.value
  end

  def test_coerces_date_values
    func = build_func do
      prop :d, Date
      def perform = d.iso8601
    end

    result = func.call_serialized("d" => "2026-01-01")
    assert_equal "2026-01-01", result.value
  end

  def test_invalid_params_raise_type_error
    func = build_func do
      prop :x, Integer
      def perform = x
    end

    assert_raises(Literal::TypeError) { func.call_serialized("x" => { bad: :shape }) }
  end

  def test_unknown_keys_raise
    func = build_func do
      prop :x, Integer
      def perform = x
    end
    assert_raises(ArgumentError) { func.call_serialized("x" => 1, "typo" => 2) }
  end
end
