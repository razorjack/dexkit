# frozen_string_literal: true

require "test_helper"
require "dex/func/test_helpers"

class TestFuncExecution < Minitest::Test
  include Dex::Func::TestHelpers
  include FuncHelpers

  def test_call_func_returns_ok_on_success
    fn = build_func { def perform = 42 }
    result = call_func(fn)
    assert result.ok?
    assert_equal 42, result.value
  end

  def test_call_func_returns_err_on_error
    fn = build_func do
      error :nope
      def perform = error!(:nope)
    end
    result = call_func(fn)
    assert result.error?
    assert_equal :nope, result.code
  end

  def test_call_func_with_params
    fn = build_func do
      prop :x, Integer
      def perform = x * 2
    end
    result = call_func(fn, x: 5)
    assert result.ok?
    assert_equal 10, result.value
  end

  def test_call_func_bang_returns_raw_value
    fn = build_func { def perform = "hello" }
    assert_equal "hello", call_func!(fn)
  end

  def test_call_func_bang_raises_on_error
    fn = build_func do
      error :boom
      def perform = error!(:boom)
    end
    err = assert_raises(Dex::Error) { call_func!(fn) }
    assert_equal :boom, err.code
  end

  def test_testing_dsl_sets_default_subject
    fn = build_func { def perform = "default" }
    self.class.testing(fn)
    result = call_func
    assert result.ok?
    assert_equal "default", result.value
  ensure
    self.class.testing(nil)
  end

  def test_call_func_without_subject_raises
    self.class.instance_variable_set(:@_dex_func_test_subject, nil)
    err = assert_raises(ArgumentError) { call_func }
    assert_match(/No func class specified/, err.message)
  end
end
