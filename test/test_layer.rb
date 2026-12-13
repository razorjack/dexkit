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

  def test_capture_outcome_error_without_message_uses_code
    captured = nil
    step = -> { throw(:_dex_halt, Dex::Halt.new(type: :error, error_code: :not_found)) }

    Dex::HaltInterceptor.new do
      Dex::Layer.new.capture_outcome(step) { |outcome| captured = outcome }
    end

    assert_equal({ status: :error, code: :not_found, message: "not_found", details: nil }, captured)
  end

  def test_capture_outcome_classifies_raised_dex_error_as_error
    captured = nil
    original = Dex::Error.new(:rejected, "no", details: { id: 1 })

    raised = assert_raises(Dex::Error) do
      Dex::Layer.new.capture_outcome(-> { raise original }) { |outcome| captured = outcome }
    end

    assert_same original, raised
    assert_equal({ status: :error, code: :rejected, message: "no", details: { id: 1 } }, captured)
  end

  def test_capture_outcome_observer_failure_does_not_mask_raised_dex_error
    error = nil
    assert_output(nil, /observer failed/) do
      error = assert_raises(Dex::Error) do
        Dex::Layer.new.capture_outcome(-> { raise Dex::Error, :rejected }) { |_| raise "observer boom" }
      end
    end
    assert_equal :rejected, error.code
  end

  # --- capture_outcome placement ---

  def outcome_recorder(outcomes)
    Class.new(Dex::Layer) do
      define_method(:call) do |_ctx, &next_step|
        capture_outcome(next_step) { |outcome| outcomes << outcome }
      end
    end
  end

  def recorded_operation(outcomes, **placement, &body)
    recorder = outcome_recorder(outcomes)
    define_operation(:CaptureOutcomeChild) do
      error :child_failed
      def perform = error!(:child_failed, "child said no")
    end

    build_operation do
      use recorder, as: :recorder, **placement
      error :declined, :unavailable, :child_failed
      rescue_from ArgumentError, as: :unavailable, message: "try later"
      class_eval(&body)
    end
  end

  def test_outer_observer_sees_error_bang_as_error
    outcomes = []
    op = recorded_operation(outcomes, at: :outer) { def perform = error!(:declined) }

    result = op.call
    assert_equal :declined, result.code
    assert_equal [{ status: :error, code: :declined, message: "declined", details: nil }], outcomes
  end

  def test_outer_observer_sees_guard_failure_as_error
    outcomes = []
    op = recorded_operation(outcomes, at: :outer) do
      guard(:closed, "Store is closed") { true }
    end

    assert_equal :closed, op.call.code
    assert_equal :error, outcomes.last[:status]
    assert_equal :closed, outcomes.last[:code]
    assert_equal "Store is closed", outcomes.last[:message]
    assert_equal [{ guard: :closed, message: "Store is closed" }], outcomes.last[:details]
  end

  def test_observer_before_transaction_sees_mapped_rescue_as_error
    outcomes = []
    op = recorded_operation(outcomes, before: :transaction) { def perform = raise(ArgumentError, "db down") }

    result = op.call
    assert_equal :unavailable, result.code
    assert_equal :error, outcomes.last[:status]
    assert_equal :unavailable, outcomes.last[:code]
    assert_equal "try later", outcomes.last[:message]
    assert_instance_of ArgumentError, outcomes.last[:details][:original]
  end

  def test_observer_before_transaction_sees_nested_call_bang_as_error
    outcomes = []
    op = recorded_operation(outcomes, before: :transaction) { def perform = CaptureOutcomeChild.call! }

    assert_equal :child_failed, op.call.code
    assert_equal({ status: :error, code: :child_failed, message: "child said no", details: nil }, outcomes.last)
  end

  def test_inner_observer_sees_unconverted_exception_as_failed
    outcomes = []
    op = recorded_operation(outcomes, at: :inner) { def perform = raise(ArgumentError, "db down") }

    assert_equal :unavailable, op.call.code
    assert_equal :failed, outcomes.last[:status]
    assert_instance_of ArgumentError, outcomes.last[:exception]
  end

  def test_inner_observer_sees_error_bang_and_nested_call_bang_as_error
    outcomes = []
    op = recorded_operation(outcomes, at: :inner) do
      prop :nested, _Boolean, default: false
      def perform = nested ? CaptureOutcomeChild.call! : error!(:declined)
    end

    op.call
    op.call(nested: true)
    assert_equal [%i[error declined], %i[error child_failed]], outcomes.map { |o| o.values_at(:status, :code) }
  end

  def test_observer_preserves_exception_identity_and_backtrace
    outcomes = []
    op = recorded_operation(outcomes, at: :outer) { def perform = CaptureOutcomeChild.call! }
    child_error = begin
      CaptureOutcomeChild.call!
    rescue Dex::Error => e
      e
    end

    error = assert_raises(Dex::Error) { op.call! }
    assert_equal :child_failed, error.code
    assert_equal child_error.backtrace.first, error.backtrace.first
  end

  def test_observer_does_not_change_other_exceptions
    outcomes = []
    op = recorded_operation(outcomes, at: :outer) { def perform = raise(KeyError, "missing") }

    error = assert_raises(KeyError) { op.call }
    assert_equal "missing", error.message
    assert_same error, outcomes.last[:exception]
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

    ctx = Dex::Execution.new(op, meta: op.meta)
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
