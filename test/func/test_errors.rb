# frozen_string_literal: true

require "test_helper"

class TestFuncErrors < Minitest::Test
  def test_error_declares_error_codes
    func = build_func do
      error :not_found
      def perform = "ok"
    end
    assert_equal [:not_found], Dex::Layer::Result.declared_errors(func)
  end

  def test_error_bang_raises_dex_error
    func = build_func do
      error :broken
      def perform = error!(:broken, "it broke")
    end
    err = assert_raises(Dex::Error) { func.call! }
    assert_equal :broken, err.code
    assert_equal "it broke", err.message
  end

  def test_error_bang_with_details
    func = build_func do
      error :invalid
      def perform = error!(:invalid, "bad", details: { field: :name })
    end
    err = assert_raises(Dex::Error) { func.call! }
    assert_equal({ field: :name }, err.details)
  end

  def test_undeclared_error_code_raises_argument_error
    func = build_func do
      error :known
      def perform = error!(:unknown, "oops")
    end
    err = assert_raises(ArgumentError) { func.call! }
    assert_match(/undeclared code :unknown/, err.message)
    assert_match(/Declared codes: \[:known\]/, err.message)
  end

  def test_multiple_error_codes
    func = build_func do
      error :not_found, :forbidden
      def perform = "ok"
    end
    assert_equal %i[not_found forbidden], Dex::Layer::Result.declared_errors(func)
  end

  def test_error_codes_must_be_symbols
    assert_raises(ArgumentError) { build_func { error "bad" } }
  end

  def test_success_type_validates_return
    func = build_func do
      success Integer
      def perform = "not an int"
    end
    assert_raises(ArgumentError) { func.call! }
  end

  def test_success_type_passes_on_match
    func = build_func do
      success Integer
      def perform = 42
    end
    assert_equal 42, func.call!
  end

  def test_success_bang_early_return
    func = build_func do
      def perform
        success!(99)
        raise "should not reach"
      end
    end
    assert_equal 99, func.call!
  end

  def test_success_bang_with_kwargs
    func = build_func do
      def perform
        success!(a: 1, b: 2)
      end
    end
    assert_equal({ a: 1, b: 2 }, func.call!)
  end

  def test_error_codes_inherited
    parent = build_func do
      error :parent_err
      def perform = "ok"
    end
    child = Class.new(parent) do
      error :child_err
    end
    assert_equal %i[parent_err child_err], Dex::Layer::Result.declared_errors(child)
  end

  def test_success_type_inherited
    parent = build_func do
      success Integer
      def perform = 42
    end
    child = Class.new(parent) { def perform = 7 }
    assert_equal 7, child.call!
  end

  def test_success_rejects_nil_false_and_literal_values
    [nil, false, 1].each do |type|
      error = assert_raises(ArgumentError) { build_func { success type } }
      assert_match(/success/, error.message)
    end
  end

  def test_error_requires_a_code
    message_only = assert_raises(ArgumentError) { build_func { error "Just a message" } }
    assert_match(/requires at least one Symbol code/, message_only.message)
  end

  def test_nested_error_with_an_undeclared_code_raises
    inner = build_func do
      error :missing
      def perform = error!(:missing)
    end
    outer = build_func do
      error :invalid
      define_method(:perform) { inner.call! }
    end

    error = assert_raises(ArgumentError) { outer.call }
    assert_match(/let Dex::Error :missing escape from perform/, error.message)
  end
end
