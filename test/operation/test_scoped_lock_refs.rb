# frozen_string_literal: true

require "test_helper"

class TestOperationScopedLockRefs < Minitest::Test
  # Grants by name, like the scoped-ref tests, but instrumented: scope
  # and check calls are counted, and each can be programmed to deny from
  # a given call onwards — simulating revocation mid-flight.
  class RevocableBridge
    attr_reader :scope_calls, :check_calls
    attr_accessor :revoke_scope_after, :deny_checks_after

    def initialize
      @scope_calls = 0
      @check_calls = 0
      @revoke_scope_after = nil
      @deny_checks_after = nil
    end

    def allowed?(_check)
      @check_calls += 1
      !(@deny_checks_after && @check_calls > @deny_checks_after)
    end

    def scope(request)
      @scope_calls += 1
      return TestModel.none if @revoke_scope_after && @scope_calls > @revoke_scope_after

      TestModel.where(name: request.principal&.dig(:owns))
    end
  end

  def setup
    setup_test_database
    Dex.configure { |c| c.transaction_adapter = :active_record }
    @mine = TestModel.create!(name: "mine")
    @bridge = RevocableBridge.new
    Dex.configure { |c| c.authorize_with = @bridge }
  end

  def teardown
    Dex.configure do |c|
      c.authorize_with = nil
      c.transaction_adapter = nil
    end
    super
  end

  def owner
    { type: :user, id: 1, owns: "mine" }
  end

  def locked_op(name = :ScopedLockOp, &extra)
    op = define_operation(name) do
      prop :model, _Ref(TestModel, scope: :authorized, to: :show, lock: true)
      authorize :model, to: :update
      class_eval(&extra) if extra
    end
    unless op.private_method_defined?(:perform, false)
      op.class_eval do
        def perform = model.name
      end
    end
    op
  end

  # --- under-lock reacquisition ---

  def test_locked_scoped_ref_resolves_and_performs
    op = locked_op

    Dex.with_actor(owner) do
      assert_equal "mine", op.call!(model: @mine.id)
    end
  end

  def test_reacquisition_replaces_in_memory_mutations
    op = locked_op

    Dex.with_actor(owner) do
      instance = op.new(model: @mine.id)
      instance.model.name = "mutated"

      assert_equal "mine", instance.call!
    end
  end

  def test_revocation_between_gate_and_lock_denies_and_rolls_back
    op = locked_op(:ScopedLockRevokeOp) do
      def perform
        model.update!(name: "changed")
        model.name
      end
    end

    Dex.with_actor(owner) do
      instance = op.new(model: @mine.id)
      # The construction scope call happened; revoke from the next scope
      # evaluation used by the under-lock reacquisition path onwards is
      # simulated by revoking after the gate's own re-scope.
      @bridge.revoke_scope_after = @bridge.scope_calls + 1

      assert_raises(Dex::Authorize::ScopedRefNotFound) { instance.call! }
    end

    assert_equal "mine", @mine.reload.name
  end

  def test_record_checks_rerun_under_the_lock_and_can_deny
    op = locked_op(:ScopedLockRecheckOp) do
      def perform
        model.update!(name: "changed")
        model.name
      end
    end

    Dex.with_actor(owner) do
      instance = op.new(model: @mine.id)
      # Allow the gate's record check (call 1); deny the under-lock
      # recheck (call 2).
      @bridge.deny_checks_after = 1

      assert_raises(Dex::NotAuthorized) { instance.call! }
    end

    assert_equal "mine", @mine.reload.name
  end

  def test_under_lock_recheck_happens_after_guards
    events = []
    op = locked_op(:ScopedLockOrderOp) do
      guard(:blocked, "Blocked") { false }
      define_method(:perform) {
        events << :perform
        model.name
      }
    end
    op.before { events << :callback }

    Dex.with_actor(owner) do
      # Deny only the recheck: guards must already have run by then, and
      # callbacks/perform must never run.
      @bridge.deny_checks_after = 1
      assert_raises(Dex::NotAuthorized) { op.call!(model: @mine.id) }
    end

    assert_empty events
  end

  def test_rescue_from_cannot_convert_a_revocation_into_a_business_error
    op = locked_op(:ScopedLockRescueOp) do
      rescue_from StandardError, as: :swallowed
    end

    Dex.with_actor(owner) do
      instance = op.new(model: @mine.id)
      @bridge.revoke_scope_after = @bridge.scope_calls + 1

      assert_raises(Dex::Authorize::ScopedRefNotFound) { instance.call! }
    end

    assert_equal "mine", @mine.reload.name
  end

  def test_rescue_from_scoped_ref_not_found_raises_at_declaration
    error = assert_raises(ArgumentError) do
      build_operation { rescue_from Dex::Authorize::ScopedRefNotFound, as: :denied }
    end
    assert_match(/cannot convert/, error.message)
  end

  # --- executor validation: the guarantee is explicit ---

  def test_transaction_false_with_scoped_locked_ref_raises
    op = locked_op(:ScopedLockNoTxOp) do
      transaction false
    end

    Dex.with_actor(owner) do
      error = assert_raises(ArgumentError) { op.call!(model: @mine.id) }
      assert_match(/disabled \(transaction false\)/, error.message)
    end
  end

  def test_removed_transaction_layer_raises
    op = locked_op(:ScopedLockRemovedTxOp)
    op.pipeline.remove(:transaction)

    Dex.with_actor(owner) do
      error = assert_raises(ArgumentError) { op.call!(model: @mine.id) }
      assert_match(/no :transaction layer/, error.message)
    end
  end

  def test_counterfeit_transaction_layer_raises
    fake = Class.new(Dex::Layer)
    op = locked_op(:ScopedLockFakeTxOp)
    op.pipeline.remove(:transaction)
    op.use(fake, as: :transaction)

    Dex.with_actor(owner) do
      error = assert_raises(ArgumentError) { op.call!(model: @mine.id) }
      assert_match(/replacement :transaction layer/, error.message)
    end
  end

  def test_missing_adapter_raises
    op = locked_op(:ScopedLockNoAdapterOp)

    Dex::Operation::TransactionAdapter.stub(:for, nil) do
      Dex.with_actor(owner) do
        error = assert_raises(ArgumentError) { op.call!(model: @mine.id) }
        assert_match(/no adapter/, error.message)
      end
    end
  end

  # --- unscoped locked refs keep today's behavior ---

  def test_unscoped_locked_refs_still_lock_in_place
    op = define_operation(:PlainLockOp) do
      prop :model, _Ref(TestModel, lock: true)
      def perform = model.name
    end

    assert_equal "mine", op.call!(model: @mine.id)
  end
end
