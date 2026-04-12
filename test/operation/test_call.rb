# frozen_string_literal: true

require "test_helper"

class TestOperationClassCall < Minitest::Test
  include OperationHelpers

  def setup
    setup_test_database
  end

  def test_class_call_with_params_returns_ok
    op = operation(params: { name: String }) { name }
    result = op.call(name: "Alice")
    assert_instance_of Dex::Ok, result
    assert_equal "Alice", result.value
  end

  def test_class_call_without_params_returns_ok
    op = operation { 42 }
    result = op.call
    assert_instance_of Dex::Ok, result
    assert_equal 42, result.value
  end

  def test_class_call_returns_err_on_error
    op = operation { error! :boom }
    result = op.call
    assert_instance_of Dex::Err, result
    assert_equal :boom, result.code
  end

  def test_class_call_bang_returns_raw_value
    op = operation(params: { name: String }) { name }
    assert_equal "Alice", op.call!(name: "Alice")
  end

  def test_class_call_bang_raises_dex_error
    op = operation { error! :boom }
    assert_raises(Dex::Error) { op.call! }
  end

  def test_class_call_is_inherited
    parent = operation(params: { x: Integer }) { x + 1 }
    child = Class.new(parent)
    assert_equal 6, child.call!(x: 5)
  end

  def test_class_call_equivalent_to_new_call
    op = operation(params: { n: Integer }) { n * n }
    assert_equal op.new(n: 7).call!, op.call!(n: 7)
  end

  def test_instance_call_returns_ok_on_success
    op = operation { 42 }
    result = op.new.call
    assert_instance_of Dex::Ok, result
    assert_equal 42, result.value
  end

  def test_instance_call_returns_err_on_dex_error
    op = operation { error! :boom, "bang" }
    result = op.new.call
    assert_instance_of Dex::Err, result
    assert_equal :boom, result.code
    assert_equal "bang", result.message
  end

  def test_instance_call_propagates_non_dex_exceptions
    op = operation { raise StandardError, "not a dex error" }
    assert_raises(StandardError) { op.new.call }
  end

  def test_instance_call_bang_returns_raw_value
    op = operation { 42 }
    assert_equal 42, op.new.call!
  end

  def test_instance_call_bang_raises_dex_error
    op = operation { error! :boom }
    assert_raises(Dex::Error) { op.new.call! }
  end
end
