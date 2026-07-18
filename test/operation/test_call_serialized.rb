# frozen_string_literal: true

require "test_helper"

class TestOperationCallSerialized < Minitest::Test
  include OperationHelpers

  def setup
    setup_test_database
  end

  def test_string_keyed_hash_executes_and_returns_ok
    op = operation(params: { name: String }) { name }
    result = op.call_serialized("name" => "Alice")
    assert_instance_of Dex::Ok, result
    assert_equal "Alice", result.value
  end

  def test_symbol_keyed_hash_also_works
    op = operation(params: { name: String }) { name }
    result = op.call_serialized(name: "Bob")
    assert_equal "Bob", result.value
  end

  def test_coerces_complex_types
    op = build_operation do
      prop :date, Date
      prop :count, Integer
      def perform
        [date.iso8601, count]
      end
    end

    result = op.call_serialized("date" => "2026-04-19", "count" => 7)
    assert_equal ["2026-04-19", 7], result.value
  end

  def test_coerces_nested_array
    op = build_operation do
      prop :tags, _Array(String)
      def perform = tags
    end

    result = op.call_serialized("tags" => %w[a b c])
    assert_equal %w[a b c], result.value
  end

  def test_invalid_params_raise_type_error
    op = operation(params: { count: Integer }) { count }
    assert_raises(Literal::TypeError) { op.call_serialized("count" => { bad: :shape }) }
  end

  def test_unknown_keys_raise_with_prescriptive_message
    op = operation(params: { count: Integer }) { count }
    err = assert_raises(Dex::InvalidInput) do
      op.call_serialized("count" => 1, "typo" => 2)
    end
    assert_match(/unknown key "typo"/, err.message)
    assert_match(/Allowed keys: :count/, err.message)
    assert_equal "$.typo", err.path
  end

  def test_unknown_symbol_keys_also_raise
    op = operation(params: { count: Integer }) { count }
    assert_raises(Dex::InvalidInput) { op.call_serialized(count: 1, typo: 2) }
  end

  def test_duplicate_string_and_symbol_keys_raise
    op = operation(params: { count: Integer }) { count }
    err = assert_raises(Dex::InvalidInput) do
      op.call_serialized("count" => 1, :count => 2)
    end
    assert_match(/both a String and a Symbol key/, err.message)
  end

  def test_non_string_symbol_keys_raise
    op = operation(params: { count: Integer }) { count }
    err = assert_raises(Dex::InvalidInput) { op.call_serialized(42 => 1) }
    assert_match(/Integer key/, err.message)
  end

  def test_uncoercible_value_raises_without_echoing_the_value
    op = build_operation do
      prop :date, Date
      def perform = date
    end

    err = assert_raises(Dex::InvalidInput) { op.call_serialized("date" => "not-a-date") }
    assert_match(/invalid value for :date/, err.message)
    assert_match(/Expected Date/, err.message)
    refute_match(/not-a-date/, err.message)
    assert_equal "$.date", err.path
  end

  def test_raises_prescriptive_error_on_non_hash_input
    op = operation(params: { count: Integer }) { count }
    err = assert_raises(Dex::InvalidInput) { op.call_serialized("oops") }
    assert_match(/expects a Hash of params, got String/, err.message)
    refute_match(/oops/, err.message)
  end

  def test_declared_error_returns_err
    op = build_operation do
      error :nope
      def perform = error!(:nope, "no")
    end

    result = op.call_serialized({})
    assert_instance_of Dex::Err, result
    assert_equal :nope, result.code
  end

  # call_serialized! (strict variant)

  def test_bang_returns_raw_value_on_success
    op = operation(params: { name: String }) { name }
    assert_equal "Alice", op.call_serialized!("name" => "Alice")
  end

  def test_bang_raises_on_declared_error
    op = build_operation do
      error :nope
      def perform = error!(:nope, "no")
    end

    err = assert_raises(Dex::Error) { op.call_serialized!({}) }
    assert_equal :nope, err.code
  end

  def test_bang_raises_on_unknown_keys
    op = operation(params: { count: Integer }) { count }
    assert_raises(ArgumentError) { op.call_serialized!("count" => 1, "typo" => 2) }
  end

  def test_ambient_context_still_applies
    op = build_operation do
      prop :user_id, Integer
      prop? :locale, String
      context :locale
      def perform = [user_id, locale]
    end

    Dex.with_context(locale: "en-US") do
      result = op.call_serialized("user_id" => 1)
      assert_equal [1, "en-US"], result.value
    end
  end
end
