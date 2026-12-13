# frozen_string_literal: true

require "test_helper"

class TestDSLValidation < Minitest::Test
  # --- error(*codes) ---

  def test_error_rejects_non_symbols
    assert_raises(ArgumentError, /must be Symbols/) do
      build_operation { error "not_found" }
    end

    assert_raises(ArgumentError, /must be Symbols/) do
      build_operation { error 42 }
    end
  end

  def test_error_accepts_symbols
    op = build_operation { error :not_found, :invalid }
    assert_equal [:not_found, :invalid], Dex::Layer::Result.declared_errors(op)
  end

  # --- rescue_from ---

  def test_rescue_from_rejects_invalid_args
    error = assert_raises(ArgumentError) do
      build_operation { rescue_from String, as: :bad }
    end
    assert_match(/expects StandardError subclasses/, error.message)

    assert_raises(ArgumentError, /must be a Symbol/) do
      build_operation { rescue_from StandardError, as: "not_a_symbol" }
    end

    assert_raises(ArgumentError, /requires at least one exception class/) do
      build_operation { rescue_from as: :oops }
    end
  end

  def test_rescue_from_rejects_non_standard_error_classes
    error = assert_raises(ArgumentError) do
      build_operation { rescue_from SignalException, as: :signal }
    end
    assert_match(/only rescues StandardError/, error.message)
  end

  def test_rescue_from_rejects_dex_error
    error = assert_raises(ArgumentError) do
      build_operation { rescue_from Dex::Error, as: :nope }
    end
    assert_match(/cannot convert Dex::Error/, error.message)
  end

  def test_rescue_from_accepts_valid_args
    op = build_operation { rescue_from StandardError, RuntimeError, as: :fail }
    assert_equal 2, Dex::Layer::Rescue.handlers(op).size
  end

  # --- async (class-level) ---

  def test_async_rejects_unknown_options
    assert_raises(ArgumentError, /unknown async option/) do
      build_operation { async queue: "low", priority: 5 }
    end
  end

  def test_async_accepts_known_options
    op = build_operation { async queue: "low" }
    assert_equal({ queue: "low" }, op.settings_for(:async))
  end

  # --- before / after / around ---

  def test_callback_rejects_invalid_forms
    assert_raises(ArgumentError, /must be a Symbol or Proc/) do
      build_operation { before "not_valid" }
    end

    assert_raises(ArgumentError, /must be a Symbol or Proc/) do
      build_operation { after 42 }
    end

    assert_raises(ArgumentError, /requires a Symbol, Proc, or block/) do
      build_operation { around }
    end
  end

  def test_callback_accepts_valid_forms
    op1 = build_operation { before :setup }
    assert_equal [[:method, :setup]], Dex::Layer::Callback.list(op1, :before)

    callable = -> {}
    op2 = build_operation { after callable }
    assert_equal [[:proc, callable]], Dex::Layer::Callback.list(op2, :after)

    op3 = build_operation { around { |c| c.call } }
    assert_equal 1, Dex::Layer::Callback.list(op3, :around).size
  end

  # --- transaction ---

  def test_transaction_rejects_invalid_input
    assert_raises(ArgumentError, /unknown transaction adapter/) do
      build_operation { transaction :redis }
    end

    assert_raises(ArgumentError, /unknown transaction adapter/) do
      build_operation { transaction adapter: :redis }
    end

    assert_raises(ArgumentError, /expects true, false, nil, or a Symbol/) do
      build_operation { transaction 42 }
    end

    assert_raises(ArgumentError, /unknown transaction option/) do
      build_operation { transaction true, retries: 2 }
    end
  end

  def test_transaction_accepts_valid_input
    op1 = build_operation { transaction false }
    assert_equal false, op1.settings_for(:transaction)[:enabled]

    op2 = build_operation { transaction :active_record }
    assert_equal :active_record, op2.settings_for(:transaction)[:adapter]
  end

  # --- async (runtime) ---

  def test_runtime_async_rejects_unknown_options
    op = build_operation { def perform = "ok" }
    assert_raises(ArgumentError, /unknown async option/) do
      op.new.async(priority: 5)
    end
  end

  def test_runtime_async_accepts_known_options
    op = build_operation { def perform = "ok" }
    proxy = op.new.async(queue: "low")
    assert_instance_of Dex::Operation::AsyncProxy, proxy
  end

  # --- success ---

  def test_success_rejects_nil_false_and_literal_values
    { nil => /was given no type \(nil\)/, false => /Did you mean _Boolean/, 123 => /Did you mean _Integer/,
      "String" => /literal value "String"/ }.each do |type, pattern|
      error = assert_raises(ArgumentError) { build_operation { success type } }
      assert_match(/success/, error.message)
      assert_match pattern, error.message
    end
  end

  def test_rejected_success_keeps_previous_type
    op = build_operation do
      success Integer
      def perform = "nope"
    end

    assert_raises(ArgumentError) { op.success false }
    assert_equal Integer, op.contract.success
    assert_raises(ArgumentError) { op.call! }
  end

  # --- error ---

  def test_error_requires_a_code
    empty = assert_raises(ArgumentError) { build_operation { error } }
    assert_match(/requires at least one Symbol code/, empty.message)

    message_only = assert_raises(ArgumentError) { build_operation { error "Just a message" } }
    assert_match(/got only a message/, message_only.message)
  end

  # --- guard / rescue_from messages ---

  def test_guard_message_must_be_a_string
    error = assert_raises(ArgumentError) { build_operation { guard(:closed, :closed_message) { false } } }
    assert_match(/guard :closed message must be a String, got: :closed_message/, error.message)

    op = build_operation { guard(:closed, "Closed") { false } }
    assert_equal "Closed", op.contract.guards.first[:message]
  end

  def test_rescue_from_message_must_be_a_string
    error = assert_raises(ArgumentError) do
      build_operation { rescue_from IOError, as: :unavailable, message: 503 }
    end
    assert_match(/message: must be a String, got: 503/, error.message)
    assert_empty Dex::Layer::Rescue.handlers(build_operation)
  end

  def test_callable_predicate_rejects_nil_and_false_guard_names
    op = build_operation { guard(:closed) { false } }

    [nil, false].each do |name|
      error = assert_raises(ArgumentError) { op.callable?(name) }
      assert_match(/guard name must be a Symbol/, error.message)
    end
    assert op.callable?
    assert op.callable?(:closed)
  end

  # --- callbacks ---

  def test_callback_rejects_callable_and_block_together
    %i[before after around].each do |type|
      error = assert_raises(ArgumentError) { build_operation { send(type, :setup) { nil } } }
      assert_match(/not both a Symbol and a block/, error.message)
    end

    error = assert_raises(ArgumentError) { build_operation { before(-> {}) { nil } } }
    assert_match(/not both a Proc and a block/, error.message)
  end

  def test_around_callback_may_skip_the_core
    op = build_operation do
      around { |_continue| nil }
      def perform = raise("never runs")
    end

    assert_nil op.call!
  end

  # --- transaction conflicts ---

  def test_transaction_rejects_conflicting_adapter
    error = assert_raises(ArgumentError) { build_operation { transaction :active_record, adapter: :redis } }
    assert_match(/declares the transaction adapter twice/, error.message)

    error = assert_raises(ArgumentError) { build_operation { transaction false, adapter: :active_record } }
    assert_match(/A disabled transaction uses no adapter/, error.message)

    error = assert_raises(ArgumentError) { build_operation { transaction adapter: 42 } }
    assert_match(/adapter must be a Symbol or String, got 42/, error.message)
  end

  def test_rejected_transaction_keeps_previous_settings
    op = build_operation { transaction false }

    assert_raises(ArgumentError) { op.transaction :active_record, adapter: :redis }
    assert_equal({ enabled: false }, op.settings_for(:transaction))

    op.transaction :active_record
    assert_equal({ enabled: true, adapter: :active_record }, op.settings_for(:transaction))
  end

  # --- async values ---

  def test_async_rejects_invalid_values
    {
      { queue: 42 } => /queue: must be a non-blank Symbol or String, got 42/,
      { queue: " " } => /queue: must be a non-blank/,
      { in: -1 } => /in: must be a non-negative number/,
      { in: Float::INFINITY } => /in: must be a non-negative number/,
      { in: "5" } => /in: must be a non-negative number/,
      { in: -5.minutes } => /in: must be a non-negative number/,
      { at: "tomorrow" } => /at: must be a Time/
    }.each do |options, pattern|
      error = assert_raises(ArgumentError) { build_operation { async(**options) } }
      assert_match pattern, error.message

      op = build_operation { def perform = nil }
      error = assert_raises(ArgumentError) { op.new.async(**options) }
      assert_match pattern, error.message
    end
  end

  def test_async_accepts_rails_durations_times_and_nil
    op = build_operation do
      async queue: :low, in: 5.minutes
      async in: nil, at: 1.hour.from_now
      async at: nil, in: 30
    end
    assert_equal({ queue: :low, in: 30, at: nil }, op.settings_for(:async))

    instance = op.new
    assert_instance_of Dex::Operation::AsyncProxy, instance.async(at: ActiveSupport::TimeZone["UTC"].now, in: nil, queue: "high")
    assert_instance_of Dex::Operation::AsyncProxy, instance.async(at: DateTime.now, in: nil)
  end

  def test_rejected_async_declaration_keeps_previous_settings
    op = build_operation { async in: 60 }
    at = 1.hour.from_now

    error = assert_raises(ArgumentError) { op.async at: at }
    assert_match(/both in: and at:/, error.message)
    assert_equal({ in: 60 }, op.settings_for(:async))

    op.async in: nil, at: at
    assert_equal({ in: nil, at: at }, op.settings_for(:async))
  end

  # --- use ---

  def test_use_rejects_duplicate_layer_names
    layer = Class.new(Dex::Layer)

    error = assert_raises(ArgumentError) { build_operation { use layer, as: :result } }
    assert_match(/pipeline step :result already exists/, error.message)
    assert_match(/distinct as:/, error.message)

    op = build_operation do
      use layer, as: :audit
      use layer, as: :audit_again, at: :inner
    end
    assert_equal %i[audit audit_again], op.pipeline.layers.map(&:name).last(2)
  end

  def test_use_rejects_non_symbol_alias
    error = assert_raises(ArgumentError) { build_operation { use Class.new(Dex::Layer), as: "audit" } }
    assert_match(/as: must be a Symbol/, error.message)
  end
end
