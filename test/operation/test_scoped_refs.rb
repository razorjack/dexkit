# frozen_string_literal: true

require "test_helper"

class TestOperationScopedRefs < Minitest::Test
  # Grants access by name: the principal's :owns key lists the TestModel
  # names it may see. No principal → no rows (fail closed).
  class OwnerBridge
    attr_reader :requests

    def initialize
      @requests = []
    end

    def allowed?(_check) = true

    def scope(request)
      @requests << request
      TestModel.where(name: request.principal&.dig(:owns))
    end
  end

  def setup
    setup_test_database
    @mine = TestModel.create!(name: "mine")
    @other = TestModel.create!(name: "other")
    @bridge = OwnerBridge.new
    Dex.configure { |c| c.authorize_with = @bridge }
  end

  def owner(owns)
    { type: :user, id: 1, owns: owns }
  end

  def scoped_op(name = :ScopedRefOp, &extra)
    define_operation(name) do
      prop :model, _Ref(TestModel, scope: :authorized, to: :show)
      def perform = model.name
      class_eval(&extra) if extra
    end
  end

  # --- resolution ---

  def test_resolves_ids_within_the_principals_scope
    op = scoped_op

    Dex.with_actor(owner("mine")) do
      assert_equal "mine", op.call!(model: @mine.id)
    end
  end

  def test_unauthorized_and_nonexistent_ids_are_identical_not_found
    op = scoped_op

    Dex.with_actor(owner("mine")) do
      unauthorized = assert_raises(Dex::Authorize::ScopedRefNotFound) { op.new(model: @other.id) }
      nonexistent = assert_raises(Dex::Authorize::ScopedRefNotFound) { op.new(model: 999_999) }

      assert_equal unauthorized.message, nonexistent.message
    end
  end

  def test_no_principal_fails_closed
    op = scoped_op

    assert_raises(Dex::Authorize::ScopedRefNotFound) { op.new(model: @mine.id) }
  end

  def test_scope_request_shape
    op = scoped_op

    Dex.with_actor(owner("mine")) { op.new(model: @mine.id) }

    request = @bridge.requests.first
    assert_equal :ref, request.purpose
    assert_equal :model, request.prop
    assert_equal :show, request.action
    assert_equal TestModel, request.subject
    assert_equal "mine", request.principal[:owns]
  end

  # --- call-time replacement ---

  def test_call_replaces_stale_in_memory_records
    op = scoped_op

    instance = Dex.with_actor(owner("mine")) { op.new(model: @mine.id) }
    instance.model.name = "mutated in memory"

    result = Dex.with_actor(owner("mine")) { instance.call! }
    assert_equal "mine", result
  end

  def test_instance_reuse_across_actors_reresolves_under_current_principal
    op = scoped_op

    instance = Dex.with_actor(owner("mine")) { op.new(model: @mine.id) }

    # Actor B cannot see the record: execution is denied the ref.
    Dex.with_actor(owner("other")) do
      assert_raises(Dex::Authorize::ScopedRefNotFound) { instance.call! }
    end
  end

  def test_replacement_uses_recorded_id_not_mutated_id
    op = scoped_op

    instance = Dex.with_actor(owner("mine")) { op.new(model: @mine.id) }
    # Point the in-memory record at a row the actor may NOT see.
    instance.model.id = @other.id

    result = Dex.with_actor(owner("mine")) { instance.call! }
    assert_equal "mine", result
  end

  def test_persisted_instance_accepted_but_reresolved_at_call
    op = scoped_op

    instance = op.new(model: @other)
    Dex.with_actor(owner("mine")) do
      assert_raises(Dex::Authorize::ScopedRefNotFound) { instance.call! }
    end
  end

  def test_unsaved_instance_rejected_prescriptively
    op = scoped_op

    error = assert_raises(ArgumentError) { op.new(model: TestModel.new(name: "x")) }
    assert_match(/persisted/, error.message)
  end

  # --- shapes: nilable and array ---

  def test_nilable_scoped_ref_accepts_nil
    op = define_operation(:NilableScopedOp) do
      prop? :model, _Ref(TestModel, scope: :authorized, to: :show)
      def perform = model&.name
    end

    Dex.with_actor(owner("mine")) do
      assert_nil op.call!
      assert_equal "mine", op.call!(model: @mine.id)
    end
  end

  def test_array_scoped_refs_resolve_each_element
    op = define_operation(:ArrayScopedOp) do
      prop :models, _Array(_Ref(TestModel, scope: :authorized, to: :show))
      def perform = models.map(&:name)
    end

    second = TestModel.create!(name: "mine")

    Dex.with_actor(owner("mine")) do
      assert_equal %w[mine mine], op.call!(models: [@mine.id, second.id])
      assert_raises(Dex::Authorize::ScopedRefNotFound) do
        op.call!(models: [@mine.id, @other.id])
      end
    end
  end

  # --- declaration validation ---

  def test_custom_coercion_block_with_scope_rejected
    error = assert_raises(ArgumentError) do
      build_operation do
        prop(:model, _Ref(TestModel, scope: :authorized, to: :show)) { |v| v }
      end
    end
    assert_match(/silently bypassing/, error.message)
  end

  def test_scoped_ref_on_anonymous_class_requires_to
    error = assert_raises(ArgumentError) do
      build_operation do
        prop :model, _Ref(TestModel, scope: :authorized)
      end
    end
    assert_match(/anonymous class/, error.message)
    assert_match(/to:/, error.message)
  end

  def test_scope_rejected_on_event_props
    error = assert_raises(ArgumentError) do
      build_event do
        prop :model, _Ref(TestModel, scope: :authorized, to: :show)
      end
    end
    assert_match(/only supported on\s+Dex::Operation/m, error.message)
  end

  def test_scope_rejected_on_query_props
    error = assert_raises(ArgumentError) do
      build_query do
        prop? :model, _Ref(TestModel, scope: :authorized, to: :show)
      end
    end
    assert_match(/only supported on\s+Dex::Operation/m, error.message)
  end

  def test_invalid_scope_value_rejected
    error = assert_raises(ArgumentError) do
      build_operation { prop :model, _Ref(TestModel, scope: :own) }
    end
    assert_match(/must be :authorized/, error.message)
  end

  def test_scope_options_require_scope
    error = assert_raises(ArgumentError) do
      build_operation { prop :model, _Ref(TestModel, to: :show) }
    end
    assert_match(/require scope: :authorized/, error.message)
  end

  # --- misconfiguration ---

  def test_missing_bridge_raises_evaluation_error
    Dex.configure { |c| c.authorize_with = nil }
    op = scoped_op

    error = assert_raises(Dex::Authorize::EvaluationError) do
      Dex.with_actor(owner("mine")) { op.new(model: @mine.id) }
    end
    assert_match(/no\s+bridge is configured/m, error.message)
  end

  def test_bridge_without_scope_raises_evaluation_error
    bridge = Object.new
    def bridge.allowed?(_check) = true
    Dex.configure { |c| c.authorize_with = bridge }
    op = scoped_op

    error = assert_raises(Dex::Authorize::EvaluationError) do
      Dex.with_actor(owner("mine")) { op.new(model: @mine.id) }
    end
    assert_match(/does not implement scope\(request\)/, error.message)
  end

  def test_scope_returning_wrong_model_raises_evaluation_error
    bridge = Object.new
    def bridge.allowed?(_check) = true
    def bridge.scope(_request) = TicketRecord.all
    Dex.configure { |c| c.authorize_with = bridge }
    op = scoped_op

    error = assert_raises(Dex::Authorize::EvaluationError) do
      Dex.with_actor(owner("mine")) { op.new(model: @mine.id) }
    end
    assert_match(/#scope returned a TicketRecord scope, expected TestModel/, error.message)
  end

  def test_scope_returning_non_queryable_raises_evaluation_error
    bridge = Object.new
    def bridge.allowed?(_check) = true
    def bridge.scope(_request) = [1, 2, 3]
    Dex.configure { |c| c.authorize_with = bridge }
    op = scoped_op

    error = assert_raises(Dex::Authorize::EvaluationError) do
      Dex.with_actor(owner("mine")) { op.new(model: @mine.id) }
    end
    assert_match(/queryable scope/, error.message)
  end

  # --- preflight ---

  def test_authorized_preflight_false_on_unauthorized_ref
    op = scoped_op(:PreflightScopedOp) do
      authorize to: :run
    end

    Dex.with_actor(owner("mine")) do
      assert op.authorized?(model: @mine.id)
      refute op.authorized?(model: @other.id)
    end
  end

  def test_preflight_reresolves_a_loaded_record_like_execution
    op = scoped_op(:PreflightLoadedOp) do
      authorize to: :run
    end

    Dex.with_actor(owner("mine")) do
      assert op.authorized?(model: @mine)
      assert op.executable?(model: @mine)

      refute op.authorized?(model: @other)
      refute op.executable?(model: @other)
      assert_raises(Dex::Authorize::ScopedRefNotFound) { op.call!(model: @other) }
    end
  end

  def test_preflight_checks_the_freshly_loaded_record
    seen = []
    op = scoped_op(:PreflightFreshOp) do
      authorize do
        seen << model.name
        true
      end
    end
    stale = TestModel.find(@mine.id)
    stale.name = "mutated in memory"

    Dex.with_actor(owner("mine")) { op.authorized?(model: stale) }

    assert_equal ["mine"], seen
  end

  def test_open_operation_preflight_counts_scoped_refs
    op = scoped_op(:PreflightOpenOp) do
      authorize false
    end

    Dex.with_actor(owner("mine")) do
      assert op.authorized?(model: @mine.id)
      refute op.authorized?(model: @other.id)
      refute op.executable?(model: @other)
    end
  end

  def test_explain_reresolves_a_loaded_record
    op = scoped_op(:ExplainLoadedOp) do
      authorize false
    end

    Dex.with_actor(owner("mine")) do
      assert op.explain(model: @mine)[:executable]

      info = op.explain(model: @other)
      refute info[:executable]
      assert_match(/ScopedRefNotFound/, info[:error])
    end
  end

  # --- unscoped refs through the resolver ---

  def test_unscoped_nilable_and_array_refs_now_coerce_ids
    op = define_operation(:UnscopedShapesOp) do
      prop? :one, _Ref(TestModel)
      prop :many, _Array(_Ref(TestModel)), default: -> { [] }
      def perform = [one&.name, many.map(&:name)]
    end

    assert_equal ["mine", ["other"]], op.call!(one: @mine.id, many: [@other.id])
    assert_equal [nil, []], op.call!
  end
end
