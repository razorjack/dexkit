# frozen_string_literal: true

require "test_helper"

class TestFuncBasics < Minitest::Test
  def test_call_invokes_perform_and_returns_value
    func = build_func { def perform = 42 }
    assert_equal 42, func.call!
  end

  def test_props_work
    func = build_func do
      prop :x, Integer
      prop :y, Integer
      def perform = x + y
    end
    assert_equal 7, func.new(x: 3, y: 4).call!
  end

  def test_optional_prop_defaults_to_nil
    func = build_func do
      prop? :label, String
      def perform = label
    end
    assert_nil func.new.call!
  end

  def test_class_level_call
    func = build_func do
      prop :n, Integer
      def perform = n * n
    end
    assert_equal 25, func.call!(n: 5)
  end

  def test_perform_is_private
    func = build_func { def perform = "ok" }
    refute func.new.respond_to?(:perform)
  end

  def test_method_added_auto_privatizes_perform
    func = build_func do
      public
      def perform = "ok"
    end
    refute func.new.respond_to?(:perform)
  end

  def test_empty_perform_returns_nil
    func = build_func
    assert_nil func.new.call!
  end

  def test_reserved_prop_names_raises
    assert_raises(ArgumentError) { build_func { prop :call, String } }
    assert_raises(ArgumentError) { build_func { prop :call!, String } }
    assert_raises(ArgumentError) { build_func { prop :perform, String } }
    assert_raises(ArgumentError) { build_func { prop :meta, String } }
    assert_raises(ArgumentError) { build_func { prop :initialize, String } }
    assert_raises(ArgumentError) { build_func { prop :props_to_h, String } }
  end

  def test_literal_type_error_on_invalid_props
    func = build_func do
      prop :name, String
      def perform = name
    end
    assert_raises(Literal::TypeError) { func.new(name: 123) }
  end

  def test_execution_id_has_fn_prefix
    seen_id = nil
    layer = Class.new(Dex::Layer) do
      define_method(:call) do |ctx, &next_step|
        seen_id = ctx.id
        next_step.call
      end
    end

    func = build_func do
      pipeline.add(:spy, layer: layer, before: :result)
      def perform = "ok"
    end
    func.call!
    assert seen_id.start_with?("fn_")
  end

  def test_use_raises_no_method_error
    err = assert_raises(NoMethodError) do
      build_func { use Dex::Layer::Transaction }
    end
    assert_match(/does not support pipeline customization/, err.message)
    assert_match(/Dex::Operation/, err.message)
  end

  def test_inheritance
    parent = build_func do
      prop :x, Integer
      def perform = x * 2
    end
    child = Class.new(parent) do
      def perform = x * 3
    end
    assert_equal 6, parent.call!(x: 3)
    assert_equal 9, child.call!(x: 3)
  end

  def test_meta_raises_no_method_error
    func = build_func { def perform = "ok" }
    err = assert_raises(NoMethodError) { func.new.meta(key: "val") }
    assert_match(/does not support meta/, err.message)
    assert_match(/Dex::Operation/, err.message)
  end

  def test_class_call_equivalent_to_new_call
    func = build_func do
      prop :n, Integer
      def perform = n + 1
    end
    assert_equal func.new(n: 7).call!, func.call!(n: 7)
  end
end
