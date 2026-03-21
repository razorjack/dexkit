# frozen_string_literal: true

require "test_helper"

class TestFuncSafe < Minitest::Test
  def test_safe_call_returns_ok_on_success
    func = build_func { def perform = 42 }
    result = func.new.safe.call
    assert_instance_of Dex::Ok, result
    assert result.ok?
    refute result.error?
    assert_equal 42, result.value!
  end

  def test_safe_call_returns_err_on_error
    func = build_func do
      error :broken
      def perform = error!(:broken, "boom")
    end
    result = func.new.safe.call
    assert_instance_of Dex::Err, result
    assert result.error?
    refute result.ok?
    assert_equal :broken, result.code
    assert_equal "boom", result.message
  end

  def test_pattern_matching_ok
    func = build_func { def perform = "hello" }
    result = func.new.safe.call
    case result
    in Dex::Ok[value]
      assert_equal "hello", value
    in Dex::Err
      flunk "expected Ok"
    end
  end

  def test_pattern_matching_err
    func = build_func do
      error :fail
      def perform = error!(:fail, "oops")
    end
    result = func.new.safe.call
    case result
    in Dex::Err[error]
      assert_equal :fail, error.code
    in Dex::Ok
      flunk "expected Err"
    end
  end

  def test_no_async_method
    func = build_func { def perform = "ok" }
    proxy = func.new.safe
    refute proxy.respond_to?(:async)
  end

  def test_match_module_included
    func = build_func { def perform = "ok" }
    assert func.ancestors.include?(Dex::Match)
  end
end
