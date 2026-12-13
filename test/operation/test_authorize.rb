# frozen_string_literal: true

require "test_helper"
require "dex/operation/test_helpers"

class TestOperationAuthorize < Minitest::Test
  include Dex::Operation::TestHelpers

  # A minimal bridge test double: records every check, answers via a
  # decider block (or a fixed answer).
  class Bridge
    attr_reader :checks

    def initialize(allow: true, &decider)
      @allow = allow
      @decider = decider
      @checks = []
    end

    def allowed?(check)
      @checks << check
      @decider ? @decider.call(check) : @allow
    end
  end

  def with_bridge(bridge)
    Dex.configure { |c| c.authorize_with = bridge }
    yield bridge
  ensure
    Dex.configure { |c| c.authorize_with = nil }
  end

  def with_authorization_context(provider)
    Dex.configure { |c| c.authorization_context = provider }
    yield
  ensure
    Dex.configure { |c| c.authorization_context = nil }
  end

  # --- stances ---

  def test_stance_undeclared_by_default
    op = build_operation
    assert_equal :undeclared, op.authorization
  end

  def test_stance_protected_with_declarations
    op = build_operation do
      authorize { true }
    end
    assert_equal :protected, op.authorization
  end

  def test_stance_open_after_authorize_false
    op = build_operation do
      authorize { true }
      authorize false
    end
    assert_equal :open, op.authorization
  end

  def test_declarations_after_authorize_false_reprotect
    op = build_operation do
      authorize false
      authorize { false }
    end
    assert_equal :protected, op.authorization
  end

  def test_stance_inherited
    parent = build_operation do
      authorize { true }
    end
    child = Class.new(parent)
    assert_equal :protected, child.authorization

    opened = Class.new(parent) { authorize false }
    assert_equal :open, opened.authorization
  end

  # --- DSL validation ---

  def test_authorize_rejects_undeclared_prop
    error = assert_raises(ArgumentError) do
      build_operation { authorize :order }
    end
    assert_match(/undeclared prop :order/, error.message)
  end

  def test_authorize_normalizes_predicate_actions
    op = build_operation do
      authorize subject: Integer, to: :cancel?
    end
    assert_equal :cancel, op._authorize_declarations.first.action
  end

  def test_duplicate_prop_action_raises
    error = assert_raises(ArgumentError) do
      build_operation do
        prop :n, Integer
        authorize :n, to: :read
        authorize :n, to: :read
      end
    end
    assert_match(/only be declared once per class/, error.message)
  end

  def test_second_unnamed_block_raises
    error = assert_raises(ArgumentError) do
      build_operation do
        authorize { true }
        authorize { false }
      end
    end
    assert_match(/unnamed authorize block/, error.message)
  end

  def test_duplicate_block_name_raises
    error = assert_raises(ArgumentError) do
      build_operation do
        authorize(as: :staff) { true }
        authorize(as: :staff) { false }
      end
    end
    assert_match(/authorize as: :staff/, error.message)
  end

  def test_child_overrides_named_block_in_place
    parent = build_operation do
      authorize(as: :staff) { false }
    end
    child = Class.new(parent) do
      authorize(as: :staff) { true }
    end

    assert_equal 1, child._authorize_declarations.size
    assert child.new.instance_exec(&child._authorize_declarations.first.block)
  end

  def test_authorize_false_takes_no_other_arguments
    error = assert_raises(ArgumentError) do
      build_operation { authorize false, to: :read }
    end
    assert_match(/takes no other arguments/, error.message)
  end

  def test_block_with_bridge_options_raises
    error = assert_raises(ArgumentError) do
      build_operation { authorize(to: :read) { true } }
    end
    assert_match(/block takes only as:/, error.message)
  end

  # --- block checks ---

  def test_block_true_allows
    op = define_operation(:BlockAllowOp) do
      authorize { true }
      def perform = :done
    end

    assert_equal :done, op.call!
  end

  def test_block_false_denies_from_call_and_call_bang
    op = define_operation(:BlockDenyOp) do
      authorize { false }
      def perform = :done
    end

    assert_raises(Dex::NotAuthorized) { op.call! }
    assert_raises(Dex::NotAuthorized) { op.call }
  end

  def test_block_sees_principal_and_instance_state
    op = define_operation(:BlockPrincipalOp) do
      prop :threshold, Integer
      authorize { principal[:clearance] >= threshold }
      def perform = :done
    end

    Dex.with_actor({ type: :agent, id: 1, clearance: 5 }) do
      assert_equal :done, op.call!(threshold: 3)
      assert_raises(Dex::NotAuthorized) { op.call!(threshold: 9) }
    end
  end

  def test_block_non_boolean_raises_evaluation_error
    op = define_operation(:BlockTruthyOp) do
      authorize { "yes" }
      def perform = :done
    end

    error = assert_raises(Dex::Authorize::EvaluationError) { op.call! }
    assert_match(/exactly true or false/, error.message)
  end

  def test_block_calling_error_bang_raises_evaluation_error
    op = define_operation(:BlockErrorBangOp) do
      error :nope
      authorize { error!(:nope) }
      def perform = :done
    end

    error = assert_raises(Dex::Authorize::EvaluationError) { op.call! }
    assert_match(/called error!\/success!/, error.message)
  end

  def test_block_exception_wrapped_never_a_dex_error
    op = define_operation(:BlockRaiseOp) do
      authorize { raise "policy backend down" }
      def perform = :done
    end

    error = assert_raises(Dex::Authorize::EvaluationError) { op.call! }
    assert_match(/policy backend down/, error.message)
    refute_kind_of Dex::Error, error

    # And instance call never converts it into an Err.
    assert_raises(Dex::Authorize::EvaluationError) { op.new.call }
  end

  # --- bridge checks ---

  def test_targetless_check_asks_bridge_with_class_subject
    op = define_operation(:TargetlessOp) do
      authorize to: :run
      def perform = :done
    end

    with_bridge(Bridge.new(allow: true)) do |bridge|
      assert_equal :done, op.call!

      check = bridge.checks.first
      assert_equal :class, check.kind
      assert_equal :run, check.action
      assert_equal op, check.subject
      assert_nil check.target
    end
  end

  def test_action_derived_from_demodulized_class_name
    op = define_operation(:CancelIt) do
      authorize
      def perform = :done
    end

    with_bridge(Bridge.new(allow: true)) do |bridge|
      op.call!
      assert_equal :cancel_it, bridge.checks.first.action
    end
  end

  def test_bridge_false_denies_with_reduced_identity
    op = define_operation(:BridgeDenyOp) do
      authorize to: :run
      def perform = :done
    end

    with_bridge(Bridge.new(allow: false)) do
      error = Dex.with_actor({ type: :user, id: 7, email: "x@y.z" }) do
        assert_raises(Dex::NotAuthorized) { op.call! }
      end

      assert_equal "BridgeDenyOp", error.operation
      assert_equal :run, error.action
      assert_equal({ type: "user", id: "7" }, error.actor_descriptor)
    end
  end

  def test_nil_principal_is_not_a_pass
    op = define_operation(:NilPrincipalOp) do
      authorize to: :run
      def perform = :done
    end

    seen_principal = :unset
    with_bridge(Bridge.new { |check|
      seen_principal = check.principal
      false
    }) do
      assert_raises(Dex::NotAuthorized) { op.call! }
      assert_nil seen_principal
    end
  end

  def test_bridge_non_boolean_raises_evaluation_error
    op = define_operation(:BridgeSlopOp) do
      authorize to: :run
      def perform = :done
    end

    with_bridge(Bridge.new { |_| "truthy" }) do |bridge|
      error = assert_raises(Dex::Authorize::EvaluationError) { op.call! }
      assert_match(/#{bridge.class}/, error.message)
      assert_match(/"truthy"/, error.message)
    end
  end

  def test_bridge_exception_wrapped_in_evaluation_error
    op = define_operation(:BridgeRaiseOp) do
      authorize to: :run
      def perform = :done
    end

    with_bridge(Bridge.new { |_| raise IOError, "policy store down" }) do
      error = assert_raises(Dex::Authorize::EvaluationError) { op.call! }
      assert_match(/IOError/, error.message)
    end
  end

  def test_missing_bridge_raises_prescriptive_evaluation_error
    op = define_operation(:NoBridgeOp) do
      authorize to: :run
      def perform = :done
    end

    error = assert_raises(Dex::Authorize::EvaluationError) { op.call! }
    assert_match(/no bridge is configured/, error.message)
    assert_match(/authorize_with/, error.message)
  end

  def test_lambda_bridge_rejected
    error = assert_raises(ArgumentError) do
      Dex.configure { |c| c.authorize_with = ->(check) { true } }
    end
    assert_match(/lambda/, error.message)
  end

  def test_authorize_with_hierarchy_override
    class_bridge = Bridge.new(allow: true)
    op = define_operation(:HierarchyBridgeOp) do
      authorize to: :run
      def perform = :done
    end
    op.authorize_with(class_bridge)

    with_bridge(Bridge.new(allow: false)) do
      assert_equal :done, op.call!
      assert_equal 1, class_bridge.checks.size
    end
  end

  # --- record checks ---

  def test_record_check_passes_loaded_record_as_target
    setup_test_database
    record = TestModel.create!(name: "target")

    op = define_operation(:RecordCheckOp) do
      prop :model, _Ref(TestModel)
      authorize :model, to: :update
      def perform = model.name
    end

    with_bridge(Bridge.new(allow: true)) do |bridge|
      assert_equal "target", op.call!(model: record.id)

      check = bridge.checks.first
      assert_equal :record, check.kind
      assert_equal :model, check.prop
      assert_equal record.id, check.target.id
      assert_equal TestModel, check.subject
      assert_equal :update, check.action
    end
  end

  def test_record_denial_includes_target_descriptor
    setup_test_database
    record = TestModel.create!(name: "target")

    op = define_operation(:RecordDenyOp) do
      prop :model, _Ref(TestModel)
      authorize :model, to: :update
      def perform = model.name
    end

    with_bridge(Bridge.new(allow: false)) do
      error = assert_raises(Dex::NotAuthorized) { op.call!(model: record.id) }
      assert_equal({ class: "TestModel", id: record.id.to_s }, error.target_descriptor)
    end
  end

  def test_record_check_skipped_for_nil_optional_ref
    setup_test_database

    op = define_operation(:NilRefCheckOp) do
      prop? :model, _Ref(TestModel)
      authorize :model, to: :update
      def perform = :done
    end

    with_bridge(Bridge.new(allow: false)) do |bridge|
      assert_equal :done, op.call!
      assert_empty bridge.checks
    end
  end

  # --- gate placement ---

  def test_gate_runs_before_guards
    order = []
    op = define_operation(:GateBeforeGuardsOp) do
      guard(:never) { true }
      authorize { false }
      def perform = :done
    end
    op.class_eval do
      define_method(:g) {}
    end

    assert_raises(Dex::NotAuthorized) { op.call! }
    # Denied before guards: the guard error (:never) never fired.
    result = begin
      op.new.call
    rescue
      :denied
    end
    assert_equal :denied, result
    order # silence unused warning
  end

  def test_outer_layer_cannot_precede_or_swallow_the_gate
    layer_ran = false
    swallowing_layer = Class.new(Dex::Layer) do
      define_method(:call) do |ctx, &next_step|
        layer_ran = true
        :swallowed
      end
    end

    op = define_operation(:OuterBypassOp) do
      authorize { false }
      def perform = :done
    end
    op.use(swallowing_layer, as: :swallow, at: :outer)

    assert_raises(Dex::NotAuthorized) { op.call! }
    refute layer_ran, "outer layer must never run when the gate denies"
  end

  def test_gate_is_not_a_pipeline_entry
    op = build_operation { authorize { false } }
    refute_includes op.pipeline.layers.map(&:name), :authorize
  end

  def test_rescue_from_cannot_catch_denial
    op = define_operation(:RescueDenialOp) do
      rescue_from StandardError, as: :swallowed
      authorize { false }
      def perform = :done
    end

    assert_raises(Dex::NotAuthorized) { op.call! }
    assert_raises(Dex::NotAuthorized) { op.call }
  end

  def test_rescue_from_not_authorized_raises_at_declaration
    error = assert_raises(ArgumentError) do
      build_operation { rescue_from Dex::NotAuthorized, as: :denied }
    end
    assert_match(/cannot convert Dex::NotAuthorized/, error.message)
  end

  def test_denial_instrumentation_carries_reduced_identity_only
    op = define_operation(:DenyInstrumentOp) do
      authorize to: :run
      def perform = :done
    end

    events = []
    subscriber = Dex::Instrumentation.subscribe(:operation_denied) { |name, payload| events << payload }

    with_bridge(Bridge.new(allow: false)) do
      Dex.with_actor({ type: :user, id: 7, email: "secret@x.y" }) do
        assert_raises(Dex::NotAuthorized) { op.call! }
      end
    end

    payload = events.first
    assert_equal "DenyInstrumentOp", payload[:class]
    assert_equal :execute, payload[:phase]
    assert_equal :run, payload[:action]
    assert_equal({ type: "user", id: "7" }, payload[:actor])
    refute_match(/secret/, payload.inspect)
  ensure
    Dex::Instrumentation.unsubscribe(subscriber)
  end

  # --- authorization context ---

  def test_context_snapshotted_once_per_evaluation
    op = define_operation(:ContextSnapshotOp) do
      authorize to: :first
      authorize subject: Integer, to: :second
      def perform = :done
    end

    calls = 0
    contexts = []
    with_authorization_context(-> {
      calls += 1
      { tenant: calls }
    }) do
      with_bridge(Bridge.new { |check|
        contexts << check.policy_context
        true
      }) do
        op.call!
      end
    end

    assert_equal 1, calls
    assert_equal [{ tenant: 1 }, { tenant: 1 }], contexts
    assert contexts.first.frozen?
  end

  def test_context_snapshot_never_freezes_provider_owned_data
    op = define_operation(:ContextOwnershipOp) do
      authorize to: :run
      def perform = :done
    end

    owned = { tags: ["a"], nested: { level: 1 } }
    seen = nil
    with_authorization_context(-> { owned }) do
      with_bridge(Bridge.new { |check|
        seen = check.policy_context
        true
      }) do
        op.call!
      end
    end

    # The snapshot is frozen...
    assert seen.frozen?
    assert seen[:tags].frozen?
    # ...but the provider's own objects stay mutable.
    refute owned.frozen?
    refute owned[:tags].frozen?
    refute owned[:nested].frozen?
    owned[:tags] << "b"
    assert_equal ["a"], seen[:tags]
  end

  def test_context_provider_must_return_hash
    op = define_operation(:ContextShapeOp) do
      authorize to: :run
      def perform = :done
    end

    with_authorization_context(-> { "nope" }) do
      with_bridge(Bridge.new(allow: true)) do
        error = assert_raises(Dex::Authorize::EvaluationError) { op.call! }
        assert_match(/must return a Hash/, error.message)
      end
    end
  end

  def test_reserved_context_key_collision_raises
    bridge = Bridge.new(allow: true)
    def bridge.reserved_context_key = :user

    op = define_operation(:ReservedKeyOp) do
      authorize to: :run
      def perform = :done
    end

    with_authorization_context(-> { { user: "spoofed" } }) do
      with_bridge(bridge) do
        error = assert_raises(Dex::Authorize::EvaluationError) { op.call! }
        assert_match(/reserves it for the principal/, error.message)
      end
    end
  end

  # --- capability validation ---

  def test_unsupported_option_rejected_not_ignored
    bridge = Bridge.new(allow: true)
    def bridge.capabilities = %i[policy]

    op = define_operation(:CapabilityOp) do
      authorize namespace: Kernel, to: :run
      def perform = :done
    end

    with_bridge(bridge) do
      error = assert_raises(Dex::Authorize::EvaluationError) { op.call! }
      assert_match(/does not support :namespace/, error.message)
    end
  end

  # --- preflight ---

  def test_authorized_preflight_semantics
    undeclared = build_operation
    refute undeclared.authorized?

    open_op = build_operation { authorize false }
    assert open_op.authorized?

    protected_allow = define_operation(:PreflightAllowOp) { authorize { true } }
    assert protected_allow.authorized?

    protected_deny = define_operation(:PreflightDenyOp) { authorize { false } }
    refute protected_deny.authorized?
  end

  def test_undeclared_operations_still_run_internally
    op = build_operation { def perform = :done }
    assert_equal :done, op.call!
    refute op.authorized?
  end

  def test_executable_requires_stance_authorization_and_guards
    undeclared = build_operation { def perform = :done }
    refute undeclared.executable?

    denied = define_operation(:ExecDeniedOp) do
      authorize { false }
      def perform = :done
    end
    refute denied.executable?

    guarded = define_operation(:ExecGuardedOp) do
      authorize { true }
      guard(:blocked, "Blocked") { true }
      def perform = :done
    end
    refute guarded.executable?

    ready = define_operation(:ExecReadyOp) do
      authorize { true }
      guard(:blocked, "Blocked") { false }
      def perform = :done
    end
    assert ready.executable?
  end

  def test_explain_reports_authorization
    op = define_operation(:ExplainAuthOp) do
      authorize(as: :staff) { false }
      def perform = :done
    end

    info = op.explain
    auth = info[:authorization]
    assert_equal :protected, auth[:stance]
    assert_equal [{ kind: :block, name: :staff }], auth[:declarations]
    assert_equal [{ kind: :block, name: :staff, allowed: false }], auth[:checks]
    refute auth[:authorized]
    refute info[:executable]
  end

  # --- assertions helpers ---

  def test_assert_operation_denied_helper
    op = define_operation(:AssertDeniedOp) do
      authorize { false }
      def perform = :done
    end

    error = assert_operation_denied(op)
    assert_kind_of Dex::NotAuthorized, error
  end

  def test_assert_operation_authorized_helper
    op = define_operation(:AssertAuthorizedOp) do
      authorize { true }
      def perform = :done
    end

    assert_operation_authorized(op)
  end

  # --- annotate ---

  def test_annotate_validates_merges_and_freezes
    parent = build_operation { annotate audience: "internal" }
    child = Class.new(parent) { annotate destructive: true }

    assert_equal({ audience: "internal", destructive: true }, child.annotations)
    assert child.annotations.frozen?

    error = assert_raises(ArgumentError) do
      build_operation { annotate at: Time.now }
    end
    assert_match(/JSON-safe/, error.message)
  end

  def test_annotations_flow_into_checks_and_contract
    op = define_operation(:AnnotatedOp) do
      annotate audience: "agents"
      authorize to: :run
      def perform = :done
    end

    with_bridge(Bridge.new(allow: true)) do |bridge|
      op.call!
      assert_equal({ audience: "agents" }, bridge.checks.first.annotations)
    end

    contract = op.contract
    assert_equal({ audience: "agents" }, contract.annotations)
    assert_equal :protected, contract.authorization
  end

  def test_annotate_does_not_freeze_caller_strings
    audience = +"internal"
    tags = [+"billing"]
    op = build_operation { annotate audience: audience, tags: tags }

    refute audience.frozen?
    refute tags.first.frozen?
    audience << "!"
    assert_equal({ audience: "internal", tags: ["billing"] }, op.annotations)
    assert op.annotations[:tags].frozen?
  end
end
