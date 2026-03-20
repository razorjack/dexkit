# frozen_string_literal: true

require "test_helper"

class TestOperationPipeline < Minitest::Test
  def setup
    setup_test_database
  end

  # --- Pipeline class ---

  def test_default_pipeline_layer_order
    names = Dex::Operation.pipeline.layers.map(&:name)
    assert_equal %i[trace result guard once lock record transaction rescue callback], names
  end

  def test_pipeline_layers_returns_frozen_list
    layers = Dex::Operation.pipeline.layers
    assert layers.frozen?
  end

  def test_pipeline_add_with_before_and_after
    pipeline = Dex::Pipeline.new
    pipeline.add(:a, layer: Dex::Layer)
    pipeline.add(:b, layer: Dex::Layer)
    pipeline.add(:c, layer: Dex::Layer, before: :b)
    assert_equal %i[a c b], pipeline.layers.map(&:name)

    pipeline2 = Dex::Pipeline.new
    pipeline2.add(:a, layer: Dex::Layer)
    pipeline2.add(:b, layer: Dex::Layer)
    pipeline2.add(:c, layer: Dex::Layer, after: :a)
    assert_equal %i[a c b], pipeline2.layers.map(&:name)
  end

  def test_pipeline_add_at_outer_and_inner
    pipeline = Dex::Pipeline.new
    pipeline.add(:a, layer: Dex::Layer)
    pipeline.add(:b, layer: Dex::Layer, at: :outer)
    assert_equal %i[b a], pipeline.layers.map(&:name)

    pipeline2 = Dex::Pipeline.new
    pipeline2.add(:a, layer: Dex::Layer)
    pipeline2.add(:b, layer: Dex::Layer, at: :inner)
    assert_equal %i[a b], pipeline2.layers.map(&:name)
  end

  def test_pipeline_remove
    pipeline = Dex::Pipeline.new
    pipeline.add(:a, layer: Dex::Layer)
    pipeline.add(:b, layer: Dex::Layer)
    pipeline.add(:c, layer: Dex::Layer)
    pipeline.remove(:b)
    assert_equal %i[a c], pipeline.layers.map(&:name)
  end

  def test_pipeline_error_cases
    # Unknown step in before
    pipeline = Dex::Pipeline.new
    pipeline.add(:a, layer: Dex::Layer)
    err1 = assert_raises(ArgumentError) { pipeline.add(:b, layer: Dex::Layer, before: :z) }
    assert_match(/pipeline step :z not found/, err1.message)

    # Unknown step in after
    err2 = assert_raises(ArgumentError) { pipeline.add(:b, layer: Dex::Layer, after: :z) }
    assert_match(/pipeline step :z not found/, err2.message)

    # Multiple positioning args
    err3 = assert_raises(ArgumentError) { pipeline.add(:b, layer: Dex::Layer, before: :a, after: :a) }
    assert_match(/specify only one/, err3.message)

    # Invalid at value
    pipeline2 = Dex::Pipeline.new
    err4 = assert_raises(ArgumentError) { pipeline2.add(:a, layer: Dex::Layer, at: :middle) }
    assert_match(/at: must be :outer or :inner/, err4.message)
  end

  def test_pipeline_dup_returns_independent_copy
    original = Dex::Pipeline.new
    original.add(:a, layer: Dex::Layer)
    copy = original.dup
    copy.add(:b, layer: Dex::Layer)
    assert_equal %i[a], original.layers.map(&:name)
    assert_equal %i[a b], copy.layers.map(&:name)
  end

  def test_pipeline_find
    pipeline = Dex::Pipeline.new
    pipeline.add(:a, layer: Dex::Layer)
    pipeline.add(:b, layer: Dex::Layer)

    entry = pipeline.find(:a)
    assert_equal :a, entry.name
    assert_equal Dex::Layer, entry.layer

    assert_nil pipeline.find(:nonexistent)
  end

  # --- Pipeline inheritance ---

  def test_child_gets_independent_pipeline_copy
    parent = build_operation
    child = build_operation(parent: parent)

    parent_layers = parent.pipeline.layers.map(&:name)
    child_layers = child.pipeline.layers.map(&:name)
    assert_equal parent_layers, child_layers
    refute_same parent.pipeline, child.pipeline
  end

  # --- use DSL ---

  def test_use_adds_custom_layer
    log = []
    layer = Class.new(Dex::Layer) do
      define_method(:call) do |ctx, &next_step|
        log << :before
        result = next_step.call
        log << :after
        result
      end
    end

    op = build_operation do
      use layer, as: :custom
      def perform = "done"
    end

    result = op.new.call
    assert_equal "done", result
    assert_equal %i[before after], log
  end

  def test_use_with_before_positioning
    log = []
    layer = Class.new(Dex::Layer) do
      define_method(:call) do |ctx, &next_step|
        log << :audit
        next_step.call
      end
    end

    op = Class.new(Dex::Operation) do
      use layer, as: :audit, before: :callback
      define_method(:perform) do
        log << :perform
        "ok"
      end
    end

    op.new.call
    assert_equal %i[audit perform], log
  end

  def test_use_derives_layer_name_from_class
    layer = Class.new(Dex::Layer)
    # Anonymous classes need explicit as:
    err = assert_raises(ArgumentError) do
      build_operation { use layer }
    end
    assert_match(/anonymous layer classes require explicit as:/, err.message)
  end

  def test_use_strips_layer_suffix_from_name
    layer = Class.new(Dex::Layer) do
      define_singleton_method(:name) { "RateLimitLayer" }
    end
    op = build_operation do
      use layer
      def perform = "ok"
    end
    assert_includes op.pipeline.layers.map(&:name), :rate_limit
  end

  def test_use_rejects_non_layer_class
    err = assert_raises(ArgumentError) do
      build_operation { use Module.new, as: :bad }
    end
    assert_match(/Dex::Layer subclass/, err.message)

    err2 = assert_raises(ArgumentError) do
      build_operation { use String, as: :bad }
    end
    assert_match(/Dex::Layer subclass/, err2.message)
  end

  def test_use_on_subclass_does_not_affect_parent
    parent = build_operation { def perform = "parent" }
    parent_layer_count = parent.pipeline.layers.size

    log = []
    layer = Class.new(Dex::Layer) do
      define_method(:call) do |ctx, &next_step|
        log << :extra
        next_step.call
      end
    end

    child = build_operation(parent: parent) do
      use layer, as: :extra
      def perform = "child"
    end

    assert_equal parent_layer_count, parent.pipeline.layers.size
    assert_equal parent_layer_count + 1, child.pipeline.layers.size

    child.new.call
    assert_equal [:extra], log
  end

  def test_use_with_bad_before_does_not_add_layer
    layer = Class.new(Dex::Layer) do
      module_eval do
        const_set(:DSL, Module.new)
      end
    end

    op = build_operation
    original_count = op.pipeline.layers.size
    assert_raises(ArgumentError) do
      op.use layer, as: :leaked, before: :nonexistent
    end

    assert_equal original_count, op.pipeline.layers.size
  end

  def test_parent_use_after_child_creation_does_not_affect_child
    parent = build_operation
    child = build_operation(parent: parent)

    child_layers_before = child.pipeline.layers.map(&:name)

    layer = Class.new(Dex::Layer)
    parent.use layer, as: :late

    assert_includes parent.pipeline.layers.map(&:name), :late
    assert_equal child_layers_before, child.pipeline.layers.map(&:name)
  end

  # --- Pipeline execute ---

  def test_pipeline_executes_in_correct_order
    log = []
    pipeline = Dex::Pipeline.new

    outer_layer = Class.new(Dex::Layer) do
      define_method(:call) do |ctx, &next_step|
        log << :outer_start
        result = next_step.call
        log << :outer_end
        result
      end
    end

    inner_layer = Class.new(Dex::Layer) do
      define_method(:call) do |ctx, &next_step|
        log << :inner_start
        result = next_step.call
        log << :inner_end
        result
      end
    end

    pipeline.add(:outer, layer: outer_layer)
    pipeline.add(:inner, layer: inner_layer)

    op = build_operation { def perform = "done" }
    ctx = Dex::Execution.new(op.new)
    pipeline.execute(ctx) { "done" }
    assert_equal %i[outer_start inner_start inner_end outer_end], log
  end

  # --- Layer with DSL and InstanceMethods ---

  def test_use_wires_dsl_and_instance_methods
    layer = Class.new(Dex::Layer) do
      const_set(:DSL, Module.new {
        def custom_setting(val)
          set(:custom, value: val)
        end
      })

      const_set(:InstanceMethods, Module.new {
        def custom_note(text)
          @_custom_notes ||= []
          @_custom_notes << text
        end
      })

      define_method(:call) do |ctx, &next_step|
        next_step.call
      end
    end

    op = build_operation do
      use layer, as: :custom
      custom_setting "hello"
      def perform
        custom_note "test"
        "done"
      end
    end

    assert_equal "hello", op.settings_for(:custom)[:value]
    result = op.new.call
    assert_equal "done", result
  end
end
