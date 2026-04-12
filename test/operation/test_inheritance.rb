# frozen_string_literal: true

require "test_helper"

class TestOperationInheritance < Minitest::Test
  def setup
    setup_test_database
  end

  # --- Layers apply at each inheritance level ---

  def test_child_operation_is_wrapped
    op = build_operation(parent: build_operation) do
      rescue_from RuntimeError, as: :runtime_error
      def perform = raise(RuntimeError)
    end
    err = assert_raises(Dex::Error) { op.new.call! }
    assert_equal :runtime_error, err.code
  end

  def test_call_is_public
    op = build_operation { def perform = "ok" }
    assert_equal "ok", op.new.call!
  end

  # --- Each layer appears once regardless of depth ---

  def test_layers_appear_once_in_child_pipeline
    parent = build_operation
    child = build_operation(parent: parent)

    layer_names = child.pipeline.layers.map(&:name)
    expected = %i[trace result guard lock transaction rescue callback]

    expected.each do |name|
      count = layer_names.count(name)
      assert_equal 1, count, ":#{name} appears #{count} times in child pipeline, expected 1"
    end
  end

  def test_layers_appear_once_in_grandchild_pipeline
    parent = build_operation
    child = build_operation(parent: parent)
    grandchild = build_operation(parent: child)

    layer_names = grandchild.pipeline.layers.map(&:name)
    expected = %i[trace result guard lock transaction rescue callback]

    expected.each do |name|
      count = layer_names.count(name)
      assert_equal 1, count, ":#{name} appears #{count} times in grandchild pipeline, expected 1"
    end
  end

  # --- Callbacks run once ---

  def test_callbacks_run_once_in_child
    log = []
    parent = build_operation do
      before { log << :callback }
      def perform = nil
    end
    child = build_operation(parent: parent)
    child.new.call!
    assert_equal 1, log.count(:callback), "callback should run exactly once"
  end

  def test_callbacks_run_once_in_grandchild
    log = []
    grandparent = build_operation do
      before { log << :callback }
      def perform = nil
    end
    parent = build_operation(parent: grandparent)
    child = build_operation(parent: parent)
    child.new.call!
    assert_equal 1, log.count(:callback), "callback should run exactly once in grandchild"
  end

  # --- rescue_from converts once ---

  def test_rescue_from_converts_once_in_child
    parent = build_operation do
      rescue_from ArgumentError, as: :bad_arg
      def perform = raise(ArgumentError, "oops")
    end
    child = build_operation(parent: parent)

    err = assert_raises(Dex::Error) { child.new.call! }
    assert_equal :bad_arg, err.code
    assert_instance_of ArgumentError, err.details[:original]
  end

  def test_rescue_from_converts_once_in_grandchild
    grandparent = build_operation do
      rescue_from ArgumentError, as: :bad_arg
      def perform = raise(ArgumentError, "oops")
    end
    parent = build_operation(parent: grandparent)
    child = build_operation(parent: parent)

    err = assert_raises(Dex::Error) { child.new.call! }
    assert_equal :bad_arg, err.code
  end

  # --- Result layer catches halt once ---

  def test_result_layer_catches_error_once_in_child
    parent = build_operation do
      error :not_found
      def perform = error!(:not_found, "gone")
    end
    child = build_operation(parent: parent)

    err = assert_raises(Dex::Error) { child.new.call! }
    assert_equal :not_found, err.code
  end

  def test_result_layer_returns_success_once_in_grandchild
    grandparent = build_operation do
      def perform = success!(42)
    end
    parent = build_operation(parent: grandparent)
    child = build_operation(parent: parent)

    assert_equal 42, child.new.call!
  end

  # --- 3-level grandchild integration test ---

  def test_grandchild_integration_all_wrappers
    log = []
    grandparent = define_operation(:IntegrationGrandparent) do
      prop :name, String
      rescue_from ArgumentError, as: :bad_arg
      before { log << :before }
      after { log << :after }

      def perform
        "Hello #{name}"
      end
    end

    parent = define_operation(:IntegrationParent, parent: grandparent)

    child = define_operation(:IntegrationGrandchild, parent: parent) do
      def perform
        "Override: #{name}"
      end
    end

    result = child.new(name: "world").call!

    assert_equal "Override: world", result
    assert_equal [:before, :after], log
  end

  def test_grandchild_integration_error_flow
    grandparent = define_operation(:ErrorFlowGrandparent) do
      prop :name, String
      error :not_found

      def perform
        error!(:not_found, "missing")
      end
    end

    parent = define_operation(:ErrorFlowParent, parent: grandparent)
    child = define_operation(:ErrorFlowGrandchild, parent: parent)

    err = assert_raises(Dex::Error) { child.new(name: "test").call! }

    assert_equal :not_found, err.code
  end

  def test_grandchild_safe_execution
    grandparent = build_operation do
      def perform = error!(:broken)
    end
    parent = build_operation(parent: grandparent)
    child = build_operation(parent: parent)

    result = child.new.call

    assert result.error?
    assert_equal :broken, result.code
  end
end
