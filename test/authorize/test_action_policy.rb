# frozen_string_literal: true

require "test_helper"
require "action_policy"

class TestAuthorizeActionPolicy < Minitest::Test
  APUser = Struct.new(:admin, :owns) do
    def to_dex_actor
      { type: "user", id: owns || (admin ? "admin" : "member") }
    end
  end

  class ModelPolicy < ActionPolicy::Base
    authorize :user

    def update?
      user.admin == true
    end

    def show?
      true
    end

    scope_for :active_record_relation do |relation|
      relation.where(name: user.owns)
    end

    scope_for :active_record_relation, :everything do |relation|
      relation
    end
  end

  class TenantPolicy < ActionPolicy::Base
    authorize :user
    authorize :tenant, allow_nil: true

    def run?
      tenant == "acme"
    end
  end

  def setup
    setup_test_database
    @mine = TestModel.create!(name: "mine")
    @other = TestModel.create!(name: "other")
    Dex.configure { |c| c.authorize_with = Dex::Authorize::ActionPolicy.new }
  end

  def teardown
    Dex.configure do |c|
      c.authorize_with = nil
      c.authorization_context = nil
    end
    super
  end

  def test_record_check_with_explicit_policy
    op = define_operation(:APUpdateOp) do
      prop :model, _Ref(TestModel)
      authorize :model, to: :update, with: ModelPolicy
      def perform = model.name
    end

    Dex.with_actor(APUser.new(true, nil)) do
      assert_equal "mine", op.call!(model: @mine.id)
    end

    Dex.with_actor(APUser.new(false, nil)) do
      assert_raises(Dex::NotAuthorized) { op.call!(model: @mine.id) }
    end
  end

  def test_scoped_ref_through_native_relation_scope
    op = define_operation(:APScopedOp) do
      prop :model, _Ref(TestModel, scope: :authorized, to: :show, with: ModelPolicy)
      def perform = model.name
    end

    Dex.with_actor(APUser.new(false, "mine")) do
      assert_equal "mine", op.call!(model: @mine.id)
      assert_raises(Dex::Authorize::ScopedRefNotFound) { op.new(model: @other.id) }
    end
  end

  def test_named_scope_via_scope_name
    op = define_operation(:APNamedScopeOp) do
      prop :model, _Ref(TestModel, scope: :authorized, to: :show,
        with: ModelPolicy, scope_name: :everything)
      def perform = model.name
    end

    Dex.with_actor(APUser.new(false, "mine")) do
      assert_equal "other", op.call!(model: @other.id)
    end
  end

  def test_authorization_context_flows_into_policy
    op = define_operation(:APContextOp) do
      authorize subject: TestModel, to: :run, with: TenantPolicy
      def perform = :done
    end

    Dex.configure { |c| c.authorization_context = -> { { tenant: "acme" } } }
    Dex.with_actor(APUser.new(false, nil)) do
      assert_equal :done, op.call!
    end

    Dex.configure { |c| c.authorization_context = -> { { tenant: "evil" } } }
    Dex.with_actor(APUser.new(false, nil)) do
      assert_raises(Dex::NotAuthorized) { op.call! }
    end
  end

  def test_reserved_user_key_collision_rejected
    op = define_operation(:APReservedOp) do
      authorize subject: TestModel, to: :run, with: ModelPolicy
      def perform = :done
    end

    Dex.configure { |c| c.authorization_context = -> { { user: "spoofed" } } }
    Dex.with_actor(APUser.new(true, nil)) do
      error = assert_raises(Dex::Authorize::EvaluationError) { op.call! }
      assert_match(/reserves it for the principal/, error.message)
    end
  end

  # ActionPolicy::Base resolves unknown rules to its default_rule
  # (manage?, false by default) — a denial through AP's own semantics,
  # not a malfunction.
  def test_unknown_rule_falls_back_to_default_rule_and_denies
    op = define_operation(:APUnknownRuleOp) do
      authorize subject: TestModel, to: :launch, with: ModelPolicy
      def perform = :done
    end

    Dex.with_actor(APUser.new(true, nil)) do
      assert_raises(Dex::NotAuthorized) { op.call! }
    end
  end
end
