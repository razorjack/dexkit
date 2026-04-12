# frozen_string_literal: true

require "test_helper"

class TestFuncContext < Minitest::Test
  def test_context_fills_prop_from_ambient
    func = build_func do
      prop :user, String
      context user: :current_user
      def perform = user
    end

    result = Dex.with_context(current_user: "alice") { func.call! }
    assert_equal "alice", result
  end

  def test_explicit_kwarg_wins_over_context
    func = build_func do
      prop :user, String
      context user: :current_user
      def perform = user
    end

    result = Dex.with_context(current_user: "alice") { func.call!(user: "bob") }
    assert_equal "bob", result
  end

  def test_identity_shorthand
    func = build_func do
      prop :locale, Symbol
      context :locale
      def perform = locale
    end

    result = Dex.with_context(locale: :fr) { func.call! }
    assert_equal :fr, result
  end

  def test_mixed_shorthand_and_mapping
    func = build_func do
      prop :locale, Symbol
      prop :user, String
      context :locale, user: :current_user
      def perform = [locale, user]
    end

    result = Dex.with_context(locale: :en, current_user: "alice") { func.call! }
    assert_equal [:en, "alice"], result
  end

  def test_context_mappings_introspection
    func = build_func do
      prop :user, String
      prop :locale, Symbol
      context user: :current_user
      context :locale
    end

    assert_equal({ user: :current_user, locale: :locale }, func.context_mappings)
  end

  def test_optional_prop_nil_when_no_context
    func = build_func do
      prop? :tenant, String
      context tenant: :current_tenant
      def perform = tenant
    end

    assert_nil func.call!
  end

  def test_optional_prop_filled_from_context
    func = build_func do
      prop? :tenant, String
      context tenant: :current_tenant
      def perform = tenant
    end

    result = Dex.with_context(current_tenant: "acme") { func.call! }
    assert_equal "acme", result
  end

  def test_context_referencing_undeclared_prop_raises
    err = assert_raises(ArgumentError) do
      build_func { context user: :current_user }
    end
    assert_match(/undeclared prop/, err.message)
  end

  def test_context_inherited
    parent = build_func do
      prop :user, String
      context user: :current_user
      def perform = user
    end
    child = Class.new(parent)

    result = Dex.with_context(current_user: "alice") { child.call! }
    assert_equal "alice", result
  end
end
