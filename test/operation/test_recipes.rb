# frozen_string_literal: true

require "test_helper"

# Runs the schema, model, and layer code published in the operation
# recipes, so the copy-ready code in the docs is the code under test. The
# fences are evaluated into RecipeSandbox; jsonb columns become json for
# SQLite.
module RecipeSandbox
  class ApplicationRecord < ActiveRecord::Base
    self.abstract_class = true
  end

  RECIPES = File.expand_path("../../docs/operation/recipes", __dir__)

  def self.fence(recipe, marker)
    path = File.join(RECIPES, "#{recipe}.md")
    source = File.read(path)
    source.to_enum(:scan, /^```ruby\n(.*?)^```$/m).each do
      code = Regexp.last_match(1)
      next unless code.include?(marker)

      line = source[0...Regexp.last_match.begin(1)].count("\n") + 1
      return [code, path, line]
    end
    raise "#{path} has no ruby fence containing #{marker.inspect}"
  end

  def self.load_recipe(recipe)
    module_eval(*fence(recipe, "< ApplicationRecord"))
    module_eval(*fence(recipe, "module Layers"))
  end

  def self.create_schema(recipe)
    code, = fence(recipe, "create_table")
    ActiveRecord::Schema.define do
      suppress_messages { instance_eval(code.gsub("t.jsonb", "t.json")) }
    end
  end

  load_recipe("recording")
  load_recipe("idempotency")
end

class TestOperationRecipes < Minitest::Test
  Records = RecipeSandbox::OperationRecord
  Claims = RecipeSandbox::OperationIdempotencyRecord

  def setup
    setup_test_database
    RecipeSandbox.create_schema("recording")
    RecipeSandbox.create_schema("idempotency")
    [Records, Claims].each(&:reset_column_information)
  end

  # --- recording ---

  def recorded_operation(name = :RecordedShip)
    define_operation(name) do
      use RecipeSandbox::Layers::Recording, after: :trace
      record

      prop :order_id, Integer
      error :rejected, :unavailable
      guard(:on_hold, "Order is on hold") { order_id.zero? }
      rescue_from IOError, as: :unavailable, message: "Warehouse unavailable"

      def perform
        error!(:rejected, "nope", details: { order_id: order_id }) if order_id == -1
        raise IOError, "socket closed" if order_id == -2
        raise "boom" if order_id == -3

        { order_id: order_id, status: "shipped" }
      end
    end
  end

  def test_recording_stores_success
    op = recorded_operation
    op.call!(order_id: 7)

    row = Records.last
    assert_equal "RecordedShip", row.name
    assert_equal "completed", row.status
    assert_equal({ "order_id" => 7 }, row.params)
    assert_equal({ "order_id" => 7, "status" => "shipped" }, row.result)
    refute_nil row.trace_id
  end

  def test_recording_stores_business_errors_guard_failures_and_mapped_errors
    op = recorded_operation
    op.call(order_id: -1)
    op.call(order_id: 0)
    op.call(order_id: -2)

    rows = Records.order(:id).to_a
    assert_equal %w[error error error], rows.map(&:status)
    assert_equal %w[rejected on_hold unavailable], rows.map(&:error_code)
    assert_equal ["nope", "Order is on hold", "Warehouse unavailable"], rows.map(&:error_message)
    assert_equal({ "order_id" => -1 }, rows[0].error_details)
    assert_equal [{ "guard" => "on_hold", "message" => "Order is on hold" }], rows[1].error_details
    assert_equal({ "original" => "IOError: socket closed" }, rows[2].error_details)
  end

  def test_recording_stores_crashes_and_reraises
    op = recorded_operation

    assert_raises(RuntimeError) { op.call(order_id: -3) }
    row = Records.last
    assert_equal ["failed", "RuntimeError", "boom"], [row.status, row.error_code, row.error_message]
  end

  def test_recording_survives_the_operation_rollback
    op = define_operation(:RecordedWrite) do
      use RecipeSandbox::Layers::Recording, after: :trace
      record
      error :rejected

      def perform
        TestModel.create!(name: "written")
        error!(:rejected)
      end
    end

    op.call
    assert_equal 0, TestModel.count
    assert_equal ["error"], Records.pluck(:status)
  end

  def test_recording_allows_retries_under_one_execution_id
    op = recorded_operation
    2.times { op.new(order_id: 7).send(:_call_with, execution_id: "op_retried") }

    assert_equal %w[op_retried op_retried], Records.pluck(:execution_id)
  end

  def test_recording_failure_is_logged_and_does_not_change_the_outcome
    op = recorded_operation
    Records.connection.drop_table(:operation_records)

    result = nil
    assert_output(nil, /capture_outcome observer failed/) { result = op.call(order_id: 7) }
    assert result.ok?
  end

  def test_record_validates_flags_and_can_be_disabled
    error = assert_raises(ArgumentError) do
      build_operation do
        use RecipeSandbox::Layers::Recording, after: :trace
        record params: "yes"
      end
    end
    assert_match(/true\/false/, error.message)

    child = define_operation(:QuietShip, parent: recorded_operation) { record false }
    child.call!(order_id: 7)
    assert_equal 0, Records.count
  end

  # --- idempotency ---

  def idempotent_operation(name = :IdempotentCharge, **once_options)
    runs = []
    op = define_operation(name) do
      use RecipeSandbox::Layers::Idempotency, after: :trace

      prop :order_id, Integer
      prop :blocked, _Boolean, default: false
      success Hash
      error :rejected, :unavailable
      guard(:on_hold, "Order is on hold") { blocked }
      rescue_from IOError, as: :unavailable, message: "Gateway unavailable"
      once :order_id, **once_options

      define_method(:perform) do
        runs << order_id
        error!(:rejected, "bad", details: { order_id: order_id }) if order_id == -1
        raise IOError, "socket closed" if order_id == -2
        raise "boom" if order_id == -3 && runs.size == 1

        { order_id: order_id, run: runs.size }
      end
    end
    [op, runs]
  end

  def test_idempotency_replays_the_original_success
    op, runs = idempotent_operation

    first = op.call!(order_id: 7)
    second = op.call!(order_id: 7)

    assert_equal({ order_id: 7, run: 1 }, first)
    assert_equal first, second
    assert_equal [7], runs
    assert_equal [%w[IdempotentCharge/order_id=7 completed]], Claims.pluck(:idempotency_key, :status)
  end

  def test_recording_outside_idempotency_includes_replays
    op = define_operation(:RecordedCharge) do
      use RecipeSandbox::Layers::Idempotency, after: :trace
      use RecipeSandbox::Layers::Recording, before: :idempotency
      record
      prop :order_id, Integer
      once :order_id
      def perform = TestModel.create!(name: "charge").id
    end

    2.times { op.call!(order_id: 7) }

    assert_equal 1, TestModel.count
    assert_equal 1, Claims.count
    assert_equal %w[completed completed], Records.pluck(:status)
  end

  def test_idempotency_replays_before_guards_after_state_changes
    op, runs = idempotent_operation

    assert op.call(order_id: 7).ok?
    assert_equal({ order_id: 7, run: 1 }, op.call!(order_id: 7, blocked: true))

    first = op.call(order_id: 8, blocked: true)
    second = op.call(order_id: 8)
    assert_equal [:on_hold, :on_hold], [first.code, second.code]
    assert_equal "Order is on hold", second.message
    assert_equal [{ guard: "on_hold", message: "Order is on hold" }], second.details
    assert_equal [7], runs
  end

  def test_idempotency_replays_business_and_mapped_errors
    op, runs = idempotent_operation

    2.times do
      result = op.call(order_id: -1)
      assert_equal [:rejected, "bad", { order_id: -1 }], [result.code, result.message, result.details]
    end
    first = op.call(order_id: -2)
    replayed = op.call(order_id: -2)
    assert_equal [:unavailable, "Gateway unavailable"], [replayed.code, replayed.message]
    assert_instance_of IOError, first.details[:original]
    assert_equal({ original: "IOError: socket closed" }, replayed.details)
    assert_equal [-1, -2], runs
  end

  def test_idempotency_releases_the_claim_after_a_crash
    op, runs = idempotent_operation

    assert_raises(RuntimeError) { op.call(order_id: -3) }
    assert_equal 0, Claims.count

    assert_equal({ order_id: -3, run: 2 }, op.call!(order_id: -3))
    assert_equal({ order_id: -3, run: 2 }, op.call!(order_id: -3))
    assert_equal [-3, -3], runs
  end

  def test_idempotency_raises_in_progress_for_a_held_key
    op, runs = idempotent_operation
    Claims.create!(idempotency_key: "IdempotentCharge/order_id=9", execution_id: "op_other",
      operation_name: "IdempotentCharge", status: "pending")

    error = assert_raises(RecipeSandbox::Layers::Idempotency::InProgress) { op.call(order_id: 9) }
    assert_match(/already running/, error.message)
    assert_empty runs
  end

  def test_idempotency_expiry_refreshes_finished_rows_but_not_live_claims
    op, runs = idempotent_operation(expires_in: 1.hour)

    op.call!(order_id: 7)
    Claims.update_all(updated_at: 2.hours.ago)
    assert_equal({ order_id: 7, run: 2 }, op.call!(order_id: 7))
    assert_equal 1, Claims.count

    Claims.update_all(status: "pending", updated_at: 2.hours.ago)
    assert_raises(RecipeSandbox::Layers::Idempotency::InProgress) { op.call(order_id: 7) }
    assert_equal [7, 7], runs
  end

  def test_idempotency_custom_key_and_ref_props
    model = TestModel.create!(name: "order")
    op = define_operation(:IdempotentWebhook) do
      use RecipeSandbox::Layers::Idempotency, after: :trace
      prop :order, _Ref(TestModel)
      success _Ref(TestModel)
      once :order
      def perform = order
    end
    keyed = define_operation(:IdempotentEvent) do
      use RecipeSandbox::Layers::Idempotency, after: :trace
      prop :event_id, String
      once { "event:#{event_id}" }
      def perform = event_id
    end

    assert_equal model, op.call!(order: model.id)
    assert_equal model, op.call!(order: model)
    assert_equal "evt_1", keyed.call!(event_id: "evt_1")
    assert_equal ["IdempotentWebhook/order=#{model.id}", "IdempotentEvent/event:evt_1"],
      Claims.order(:id).pluck(:idempotency_key)
  end

  def test_once_validates_its_declaration
    bad = {
      -> { once } => /prop names or a key block/,
      -> { once(:order_id) { "k" } } => /prop names or a key block/,
      -> { once :missing } => /undeclared prop/,
      -> { once :order_id, expires_in: 0 } => /positive duration/,
      -> { once :order_id, expires_in: "1 day" } => /positive duration/
    }
    bad.each do |declaration, pattern|
      error = assert_raises(ArgumentError) do
        build_operation do
          use RecipeSandbox::Layers::Idempotency, after: :trace
          prop :order_id, Integer
          instance_exec(&declaration)
        end
      end
      assert_match pattern, error.message
    end

    blank = define_operation(:IdempotentBlankKey) do
      use RecipeSandbox::Layers::Idempotency, after: :trace
      once { "" }
    end
    assert_raises(ArgumentError) { blank.call }
  end
end
