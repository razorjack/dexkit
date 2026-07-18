# frozen_string_literal: true

require "test_helper"

class TestOperationAsyncIdentity < Minitest::Test
  include ActiveJob::TestHelper

  # Principals resolvable by id through the test loader.
  USERS = {}

  TestUser = Struct.new(:id, :clearance) do
    def to_dex_actor
      { type: "test_user", id: id }
    end
  end

  class AllowBridge
    def allowed?(_check) = true
  end

  class PrincipalGate
    def allowed?(check) = !check.principal.nil?
  end

  def setup
    setup_test_database
    USERS.clear
    clear_enqueued_jobs
    clear_performed_jobs
  end

  def teardown
    Dex.configure do |c|
      c.principal_loader = nil
      c.authorize_with = nil
    end
    super
  end

  def with_loader
    Dex.configure do |c|
      c.principal_loader = ->(descriptor) { USERS[descriptor[:id]] }
    end
    yield
  end

  def user(id, clearance: 1)
    USERS[id] = TestUser.new(id, clearance)
  end

  # --- envelope transport ---

  def test_no_loader_means_no_envelope
    op = define_operation(:NoEnvelopeOp) do
      def perform = :done
    end

    Dex.with_actor(user("u1")) { op.new.async.call }

    job = enqueued_jobs.last
    refute job[:args].first.key?("identity")
  end

  def test_envelope_carries_reduced_identity_only
    op = define_operation(:EnvelopeShapeOp) do
      def perform = :done
    end

    with_loader do
      Dex.with_actor(user("u1"), note: "sensitive-extra") { op.new.async.call }
    end

    identity = enqueued_jobs.last[:args].first["identity"]
    descriptor = identity["descriptor"]
    assert_equal 1, identity["v"]
    assert_equal "test_user", descriptor["type"]
    assert_equal "u1", descriptor["id"]
    refute_match(/sensitive-extra/, identity.inspect)
  end

  def test_worker_restores_fresh_authority_through_the_loader
    seen = nil
    op = define_operation(:RestoreAuthorityOp) do
      define_method(:perform) do
        seen = { principal: Dex.principal, actor: Dex.actor }
      end
    end

    with_loader do
      alice = user("u1", clearance: 9)
      perform_enqueued_jobs do
        Dex.with_actor(alice) { op.new.async.call }
      end

      assert_same alice, seen[:principal]
      assert_equal "test_user", seen[:actor][:type]
      assert_equal "u1", seen[:actor][:id]
    end
  end

  def test_queued_claims_are_not_authority_loader_nil_denies
    performed = false
    op = define_operation(:RevokedPrincipalOp) do
      define_method(:perform) { performed = true }
    end

    with_loader do
      Dex.with_actor(user("u1")) { op.new.async.call }
      USERS.clear # revoked between enqueue and execution
      perform_enqueued_jobs
    end

    refute performed
  end

  def test_descriptor_mismatch_denies
    performed = false
    op = define_operation(:MismatchPrincipalOp) do
      define_method(:perform) { performed = true }
    end

    with_loader do
      Dex.with_actor(user("u1")) { op.new.async.call }
      # The loader now returns a different principal for that id.
      USERS["u1"] = TestUser.new("u2", 1)
      perform_enqueued_jobs
    end

    refute performed
  end

  def test_loader_exception_is_retryable_infrastructure_failure
    op = define_operation(:LoaderCrashOp) do
      def perform = :done
    end

    Dex.configure { |c| c.principal_loader = ->(_descriptor) { raise IOError, "identity store down" } }
    Dex.configure { |c| c.authorize_with = AllowBridge.new }

    Dex.with_actor(user("u1")) { op.new.async.call }

    error = assert_raises(IOError) { perform_enqueued_jobs }
    assert_match(/identity store down/, error.message)
  end

  def test_nested_protected_operation_fails_closed_without_a_loader
    nested_ran = false
    nested = define_operation(:NestedProtectedOp) do
      authorize to: :run
      define_method(:perform) { nested_ran = true }
    end

    op = define_operation(:OpenOuterAsyncOp) do
      define_method(:perform) { NestedProtectedOp.call! }
    end
    _ = nested

    Dex.configure { |c| c.authorize_with = PrincipalGate.new }

    Dex.with_actor(user("u1")) { op.new.async.call }
    perform_enqueued_jobs

    refute nested_ran
  end

  # --- enqueue-time gate ---

  def test_protected_enqueue_denied_at_enqueue_with_phase
    op = define_operation(:EnqueueDeniedOp) do
      authorize to: :run
      def perform = :done
    end

    deny_bridge = Object.new
    def deny_bridge.allowed?(_check) = false
    Dex.configure { |c| c.authorize_with = deny_bridge }

    phases = []
    subscriber = Dex::Instrumentation.subscribe(:operation_denied) { |_, payload| phases << payload[:phase] }

    with_loader do
      assert_raises(Dex::NotAuthorized) { op.new.async.call }
    end

    assert_equal [:enqueue], phases
    assert_empty enqueued_jobs
  ensure
    Dex::Instrumentation.unsubscribe(subscriber)
  end

  def test_protected_enqueue_without_loader_raises_prescriptively
    op = define_operation(:LoaderlessProtectedOp) do
      authorize to: :run
      def perform = :done
    end

    Dex.configure { |c| c.authorize_with = AllowBridge.new }

    error = assert_raises(ArgumentError) { op.new.async.call }
    assert_match(/principal_loader/, error.message)
    assert_empty enqueued_jobs
  end

  # --- denied tickets ---

  class FlippableBridge
    attr_accessor :allow

    def initialize = @allow = true
    def allowed?(_check) = @allow
  end

  def test_execution_denial_produces_denied_ticket
    op = define_operation(:DeniedTicketOp) do
      authorize to: :run
      def perform = :done
    end

    bridge = FlippableBridge.new
    Dex.configure { |c| c.authorize_with = bridge }

    with_loader do
      with_ticket_class do
        ticket = Dex.with_actor(user("u1")) { op.new.async.call }
        bridge.allow = false # policy changed between enqueue and execution
        perform_enqueued_jobs
        ticket.reload

        assert ticket.denied?
        assert ticket.terminal?
        assert_equal "denied", ticket.status

        error = assert_raises(Dex::NotAuthorized) { ticket.outcome }
        assert_equal "DeniedTicketOp", error.operation
        assert_equal :run, error.action
        assert_equal({ type: "test_user", id: "u1" }, error.actor_descriptor)

        assert_raises(Dex::NotAuthorized) { ticket.wait(0.1) }
        assert_raises(Dex::NotAuthorized) { ticket.wait!(0.1) }

        json = ticket.as_json
        assert_equal %w[id execution_id name status], json.keys
        assert_equal "denied", json["status"]
      end
    end
  end

  def test_scoped_ref_revocation_produces_denied_ticket_with_target
    owner_bridge = Object.new
    def owner_bridge.allowed?(_check) = true
    def owner_bridge.scope(request) = TestModel.where(name: request.principal&.clearance.to_s)
    Dex.configure { |c| c.authorize_with = owner_bridge }

    record = TestModel.create!(name: "9")
    op = define_operation(:ScopedTicketOp) do
      prop :model, _Ref(TestModel, scope: :authorized, to: :show)
      def perform = model.name
    end

    with_loader do
      with_ticket_class do
        ticket = Dex.with_actor(user("u1", clearance: 9)) { op.new(model: record.id).async.call }
        USERS["u1"] = TestUser.new("u1", 0) # scope narrows before the worker runs
        perform_enqueued_jobs
        ticket.reload

        assert ticket.denied?
        error = assert_raises(Dex::NotAuthorized) { ticket.outcome }
        assert_equal({ class: "TestModel" }, error.target_descriptor)
      end
    end
  end

  # --- events ---

  def test_event_handler_restores_identity
    seen = nil
    event_class = define_event("IdentityCarryingEvent") do
      prop :n, Integer
    end
    define_handler("IdentityCarryingHandler") do
      on event_class
      mode :async
      define_method(:perform) { seen = Dex.principal }
    end

    with_loader do
      alice = user("u1")
      perform_enqueued_jobs do
        Dex.with_actor(alice) { event_class.new(n: 1).publish }
      end

      assert_same alice, seen
    end
  end

  def test_processor_retries_forward_the_envelope
    attempts = []
    event_class = define_event("RetryIdentityEvent") do
      prop :n, Integer
    end
    define_handler("RetryIdentityHandler") do
      on event_class
      mode :async
      retries 2
      define_method(:perform) do
        attempts << Dex.principal
        raise "transient" if attempts.size == 1
      end
    end

    with_loader do
      alice = user("u1")
      perform_enqueued_jobs do
        Dex.with_actor(alice) { event_class.new(n: 1).publish }
      end

      assert_equal 2, attempts.size
      assert_same alice, attempts.last
    end
  end

  def test_processor_never_retries_denials
    attempts = 0
    protected_op = define_operation(:HandlerNestedProtectedOp) do
      authorize to: :run
      def perform = :done
    end
    _ = protected_op

    event_class = define_event("DenialRetryEvent") do
      prop :n, Integer
    end
    define_handler("DenialRetryHandler") do
      on event_class
      mode :async
      retries 3
      define_method(:perform) do
        attempts += 1
        HandlerNestedProtectedOp.call!
      end
    end

    deny_bridge = Object.new
    def deny_bridge.allowed?(_check) = false
    Dex.configure { |c| c.authorize_with = deny_bridge }

    with_loader do
      perform_enqueued_jobs do
        Dex.with_actor(user("u1")) { event_class.new(n: 1).publish }
      end
    end

    assert_equal 1, attempts
  end
end
