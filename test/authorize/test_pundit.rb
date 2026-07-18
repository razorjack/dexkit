# frozen_string_literal: true

require "test_helper"
require "pundit"

# Top-level so Pundit::PolicyFinder resolves it by naming convention.
class TestModelPolicy
  attr_reader :user, :record

  def initialize(user, record)
    @user = user
    @record = record
  end

  def update?
    user&.admin == true
  end

  def show?
    user ? record.name == user.owns : false
  end

  class Scope
    def initialize(user, scope)
      @user = user
      @scope = scope
    end

    def resolve
      @user ? @scope.where(name: @user.owns) : @scope.none
    end
  end
end

class TestAuthorizePundit < Minitest::Test
  PunditUser = Struct.new(:admin, :owns) do
    def to_dex_actor
      { type: "user", id: owns || (admin ? "admin" : "member") }
    end
  end

  def setup
    setup_test_database
    @mine = TestModel.create!(name: "mine")
    @other = TestModel.create!(name: "other")
    Dex.configure { |c| c.authorize_with = Dex::Authorize::Pundit.new }
  end

  def teardown
    Dex.configure { |c| c.authorize_with = nil }
    super
  end

  def test_record_check_through_conventional_policy
    op = define_operation(:PunditUpdateOp) do
      prop :model, _Ref(TestModel)
      authorize :model, to: :update
      def perform = model.name
    end

    Dex.with_actor(PunditUser.new(true, nil)) do
      assert_equal "mine", op.call!(model: @mine.id)
    end

    Dex.with_actor(PunditUser.new(false, nil)) do
      assert_raises(Dex::NotAuthorized) { op.call!(model: @mine.id) }
    end
  end

  def test_explicit_policy_class_via_with
    always_policy = Class.new do
      def initialize(_user, _record) = nil
      def run? = true
    end

    op = define_operation(:PunditWithExplicitOp) do
      authorize subject: TestModel, to: :run, with: always_policy
      def perform = :done
    end

    Dex.with_actor(PunditUser.new(false, nil)) do
      assert_equal :done, op.call!
    end
  end

  def test_scoped_ref_resolves_through_policy_scope
    op = define_operation(:PunditScopedOp) do
      prop :model, _Ref(TestModel, scope: :authorized, to: :show)
      def perform = model.name
    end

    Dex.with_actor(PunditUser.new(false, "mine")) do
      assert_equal "mine", op.call!(model: @mine.id)
      assert_raises(Dex::Authorize::ScopedRefNotFound) { op.new(model: @other.id) }
    end
  end

  def test_nil_principal_scope_fails_closed
    op = define_operation(:PunditNilScopeOp) do
      prop :model, _Ref(TestModel, scope: :authorized, to: :show)
      def perform = model.name
    end

    assert_raises(Dex::Authorize::ScopedRefNotFound) { op.new(model: @mine.id) }
  end

  def test_missing_policy_becomes_evaluation_error
    orphan = Class.new
    op = define_operation(:PunditOrphanOp) {}
    op.class_eval do
      authorize subject: orphan, to: :run
      def perform = :done
    end

    Dex.with_actor(PunditUser.new(true, nil)) do
      error = assert_raises(Dex::Authorize::EvaluationError) { op.call! }
      assert_match(/allowed\? raised/, error.message)
    end
  end

  def test_unsupported_options_rejected_not_ignored
    op = define_operation(:PunditNamespaceOp) do
      authorize subject: TestModel, to: :run, namespace: Kernel
      def perform = :done
    end

    Dex.with_actor(PunditUser.new(true, nil)) do
      error = assert_raises(Dex::Authorize::EvaluationError) { op.call! }
      assert_match(/does not support :namespace/, error.message)
    end

    error = assert_raises(Dex::Authorize::EvaluationError) do
      define_operation(:PunditScopeTypeOp) do
        prop :model, _Ref(TestModel, scope: :authorized, to: :show, scope_type: :relation)
        def perform = model.name
      end.new(model: 1)
    end
    assert_match(/does not support :scope_type/, error.message)
  end
end
