# frozen_string_literal: true

require "test_helper"

class TestLayer < Minitest::Test
  def setup
    setup_test_database
  end

  # --- capture_outcome ---

  def test_capture_outcome_completed
    layer = Dex::Layer.new
    captured = nil
    step = -> { "success_value" }

    result = layer.capture_outcome(step) { |outcome| captured = outcome }

    assert_equal :completed, captured[:status]
    assert_equal "success_value", captured[:result]
    assert_equal "success_value", result
  end

  def test_capture_outcome_error
    layer = Dex::Layer.new
    captured = nil
    step = -> {
      throw(:_dex_halt, Dex::Halt.new(
        type: :error,
        error_code: :not_found,
        error_message: "gone",
        error_details: { id: 42 }
      ))
    }

    # Wrap in HaltInterceptor to catch the rethrown halt
    interceptor = Dex::HaltInterceptor.new do
      layer.capture_outcome(step) { |outcome| captured = outcome }
    end

    assert_equal :error, captured[:status]
    assert_equal :not_found, captured[:code]
    assert_equal "gone", captured[:message]
    assert_equal({ id: 42 }, captured[:details])
    assert interceptor.error?
  end

  def test_capture_outcome_failed
    layer = Dex::Layer.new
    captured = nil
    step = -> { raise "boom" }

    error = assert_raises(RuntimeError) do
      layer.capture_outcome(step) { |outcome| captured = outcome }
    end

    assert_equal :failed, captured[:status]
    assert_instance_of RuntimeError, captured[:exception]
    assert_equal "boom", error.message
  end

  def test_capture_outcome_block_always_runs
    layer = Dex::Layer.new

    # On success
    success_ran = false
    layer.capture_outcome(-> { "ok" }) { |_| success_ran = true }
    assert success_ran

    # On exception
    error_ran = false
    assert_raises(RuntimeError) do
      layer.capture_outcome(-> { raise "boom" }) { |_| error_ran = true }
    end
    assert error_ran
  end

  def test_capture_outcome_observer_failure_does_not_mask_original
    layer = Dex::Layer.new

    # Success path — observer raises, but result still returned (and warned)
    result = nil
    assert_output(nil, /\[Dex\] capture_outcome observer failed: observer boom/) do
      result = layer.capture_outcome(-> { "ok" }) { |_| raise "observer boom" }
    end
    assert_equal "ok", result

    # Exception path — observer raises, but original exception propagates
    error = nil
    assert_output(nil, /observer failed/) do
      error = assert_raises(RuntimeError) do
        layer.capture_outcome(-> { raise "original" }) { |_| raise "observer boom" }
      end
    end
    assert_equal "original", error.message
  end

  def test_capture_outcome_in_layer_with_pipeline
    captured = nil

    recording_layer = Class.new(Dex::Layer) do
      define_method(:call) do |ctx, &next_step|
        capture_outcome(next_step) do |outcome|
          captured = outcome
        end
      end
    end

    op_class = Class.new(Dex::Operation) do
      use recording_layer, as: :recorder, before: :transaction
      define_method(:perform) { { greeting: "hello" } }
    end

    result = op_class.new.call!
    assert_equal({ greeting: "hello" }, result)
    assert_equal :completed, captured[:status]
    assert_equal({ greeting: "hello" }, captured[:result])
  end

  # --- replay_outcome ---

  def test_replay_outcome_completed
    layer = Dex::Layer.new

    record = Struct.new(:status, :result, :error_code, :error_message, :error_details, keyword_init: true)
      .new(status: "completed", result: { "url" => "/done" })

    result = layer.replay_outcome(record, nil)
    assert_equal({ url: "/done" }, result)
  end

  def test_replay_outcome_completed_with_type_coercion
    layer = Dex::Layer.new

    op_class = define_operation(:ReplayTypedOp) do
      success Date
      def perform = nil
    end

    record = Struct.new(:status, :result, :error_code, :error_message, :error_details, keyword_init: true)
      .new(status: "completed", result: "2025-06-15")

    result = layer.replay_outcome(record, op_class)
    assert_instance_of Date, result
    assert_equal Date.new(2025, 6, 15), result
  end

  def test_replay_outcome_error
    layer = Dex::Layer.new

    record = Struct.new(:status, :result, :error_code, :error_message, :error_details, keyword_init: true)
      .new(status: "error", error_code: "not_found", error_message: "gone", error_details: { "id" => 42 })

    error = assert_raises(Dex::Error) { layer.replay_outcome(record, nil) }
    assert_equal :not_found, error.code
    assert_equal "gone", error.message
    assert_equal({ id: 42 }, error.details)
  end

  def test_replay_outcome_non_terminal_raises_argument_error
    layer = Dex::Layer.new

    %w[pending running failed].each do |status|
      record = Struct.new(:status, keyword_init: true).new(status: status)

      error = assert_raises(ArgumentError) { layer.replay_outcome(record, nil) }
      assert_match(/replay_outcome expects a terminal record/, error.message)
      assert_match(status.inspect, error.message)
    end
  end

  # --- ctx.meta ---

  def test_ctx_meta_default_empty_frozen
    op = Class.new(Dex::Operation) { def perform = nil }.new
    ctx = Dex::Execution.new(op)
    assert_equal({}, ctx.meta)
    assert ctx.meta.frozen?
  end

  def test_meta_available_in_ctx
    seen_meta = nil
    layer = Class.new(Dex::Layer) do
      define_method(:call) do |ctx, &next_step|
        seen_meta = ctx.meta
        next_step.call
      end
    end

    op_class = Class.new(Dex::Operation) do
      use layer, as: :spy
      define_method(:perform) { nil }
    end

    op_class.new.meta(idempotency_key: "webhook-123").call!
    assert_equal({ idempotency_key: "webhook-123" }, seen_meta)
  end

  def test_meta_chainable
    op = Class.new(Dex::Operation) { def perform = nil }.new
    result = op.meta(a: 1)
    assert_same op, result
  end

  def test_meta_merges_multiple_calls
    op = Class.new(Dex::Operation) { def perform = nil }.new
    op.meta(a: 1).meta(b: 2)

    ctx = Dex::Execution.new(op, meta: op.instance_variable_get(:@_dex_meta))
    assert_equal({ a: 1, b: 2 }, ctx.meta)
  end

  def test_meta_persists_across_calls
    op = Class.new(Dex::Operation) { def perform = nil }.new
    op.meta(source: "webhook")
    op.call!
    op.call! # second call: meta must still be there
    assert_equal({ source: "webhook" }, op.meta)
  end

  def test_meta_no_arg_returns_live_hash_readable_in_perform
    seen = nil
    op = Class.new(Dex::Operation) do
      define_method(:perform) { seen = meta[:source] }
    end.new
    op.meta(source: "cron").call!
    assert_equal "cron", seen
  end

  def test_meta_writable_via_bracket_assignment
    op = Class.new(Dex::Operation) { def perform = nil }.new
    op.meta[:key] = "value"
    assert_equal "value", op.meta[:key]
  end

  # --- ctx.ticketed? ---

  def test_ticketed_false_for_sync
    op = Class.new(Dex::Operation) { def perform = nil }.new
    ctx = Dex::Execution.new(op)
    refute ctx.ticketed?
  end

  def test_ticketed_false_for_pre_assigned_id_without_flag
    op = Class.new(Dex::Operation) { def perform = nil }.new
    ctx = Dex::Execution.new(op, id: "op_preassigned123456789")
    refute ctx.ticketed?
  end

  def test_ticketed_true_only_with_explicit_flag
    op = Class.new(Dex::Operation) { def perform = nil }.new
    ctx = Dex::Execution.new(op, ticketed: true)
    assert ctx.ticketed?
  end

  # --- props_to_h ---

  def test_props_to_h
    op_class = Class.new(Dex::Operation) do
      prop :name, String
      prop :count, Integer
      define_method(:perform) { nil }
    end

    op = op_class.new(name: "Alice", count: 5)
    assert_equal({ "name" => "Alice", "count" => 5 }, op.props_to_h)
  end

  # --- Dex::Id.scope_key ---

  def test_scope_key_sorts_and_joins
    key = Dex::Id.scope_key("MyOp", product_id: 7, user_id: 42)
    assert_equal "MyOp/product_id=7/user_id=42", key
  end

  def test_scope_key_url_encodes_values
    key = Dex::Id.scope_key("Webhook::Process", url: "https://example.com/hook?a=1")
    assert_equal "Webhook::Process/url=https%3A%2F%2Fexample.com%2Fhook%3Fa%3D1", key
  end

  def test_scope_key_validates_namespace
    assert_raises(ArgumentError) { Dex::Id.scope_key("", x: 1) }
  end

  def test_scope_key_requires_components
    assert_raises(ArgumentError) { Dex::Id.scope_key("MyOp") }
  end
end
