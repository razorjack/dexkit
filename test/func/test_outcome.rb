# frozen_string_literal: true

require "test_helper"

class TestFuncOutcome < Minitest::Test
  def test_call_returns_ok_on_success
    func = build_func { def perform = 42 }
    result = func.new.call
    assert_instance_of Dex::Ok, result
    assert result.ok?
    refute result.error?
    assert_equal 42, result.value!
  end

  def test_call_returns_err_on_error
    func = build_func do
      error :broken
      def perform = error!(:broken, "boom")
    end
    result = func.new.call
    assert_instance_of Dex::Err, result
    assert result.error?
    refute result.ok?
    assert_equal :broken, result.code
    assert_equal "boom", result.message
  end

  def test_pattern_matching_ok
    func = build_func { def perform = "hello" }
    result = func.new.call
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
    result = func.new.call
    case result
    in Dex::Err[error]
      assert_equal :fail, error.code
    in Dex::Ok
      flunk "expected Err"
    end
  end

  def test_match_module_included
    func = build_func { def perform = "ok" }
    assert func.ancestors.include?(Dex::Match)
  end

  def test_ok_inspect_shows_func_source
    func = build_func do
      def self.name = "Tax::Calculate"
      def perform = 42
    end
    result = func.new.call
    assert_match(/Dex::Ok\(Tax::Calculate\)/, result.inspect)
  end

  def test_err_inspect_shows_func_source_and_declared_codes
    func = build_func do
      def self.name = "Tax::Calculate"
      error :rate_missing, :invalid_jurisdiction
      def perform = error!(:rate_missing, "No rate found")
    end
    result = func.new.call
    assert_match(/Dex::Err\(Tax::Calculate\)/, result.inspect)
    assert_match(/:rate_missing/, result.inspect)
    assert_match(/declared:.*:rate_missing/, result.inspect)
    assert_match(/declared:.*:invalid_jurisdiction/, result.inspect)
  end

  def test_call_bang_returns_raw_value_on_success
    func = build_func { def perform = 42 }
    assert_equal 42, func.new.call!
  end

  def test_call_bang_raises_on_dex_error
    func = build_func do
      error :broken
      def perform = error!(:broken, "boom")
    end
    err = assert_raises(Dex::Error) { func.new.call! }
    assert_equal :broken, err.code
  end

  def test_call_propagates_non_dex_exceptions
    func = build_func { def perform = raise StandardError, "boom" }
    assert_raises(StandardError) { func.new.call }
  end
end
