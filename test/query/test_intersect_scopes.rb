# frozen_string_literal: true

require "test_helper"

class TestQueryIntersectScopes < Minitest::Test
  def setup
    setup_query_database
    seed_query_users
  end

  def intersect(base, scoped)
    Dex::Query::Backend.intersect_scopes(base, scoped)
  end

  # AR merge is last-writer-wins on conflicting predicates — the exact
  # behavior an authorization scope must never have. Intersection keeps
  # both predicates: the result satisfies base AND scoped.

  def test_conflicting_predicates_intersect_to_empty
    base = QueryUser.where(role: "admin")
    scoped = QueryUser.where(role: "user")

    assert_equal ["Bob", "Charlie"], base.merge(scoped).map(&:name).sort # the flaw intersect_scopes exists to avoid
    assert_equal 0, intersect(base, scoped).count
  end

  def test_overlapping_predicates_narrow
    base = QueryUser.where(status: "active")
    scoped = QueryUser.where(role: "user")

    assert_equal ["Bob"], intersect(base, scoped).map(&:name)
  end

  def test_result_keeps_base_attributes
    scoped = QueryUser.where(role: "user")
    record = intersect(QueryUser.all, scoped).order(:name).first

    assert_equal "Bob", record.name
    assert_equal "bob@example.com", record.email
  end

  def test_inner_relation_with_preexisting_select_is_replaced
    scoped = QueryUser.where(role: "user").select(:name, :email)

    result = intersect(QueryUser.where(status: "active"), scoped)
    assert_equal ["Bob"], result.map(&:name)
  end

  def test_accepts_model_classes_as_scopes
    assert_equal 3, intersect(QueryUser, QueryUser).count
  end

  def test_rejects_non_queryable_scopes
    error = assert_raises(ArgumentError) { intersect(QueryUser.all, [1, 2]) }

    assert_match(/queryable scopes/, error.message)
  end

  def test_rejects_model_mismatch
    ActiveRecord::Schema.define do
      suppress_messages do
        create_table :query_widgets, force: true do |t|
          t.string :label
        end
      end
    end
    widget_class = Class.new(ActiveRecord::Base) { self.table_name = "query_widgets" }

    error = assert_raises(ArgumentError) { intersect(QueryUser.all, widget_class.all) }

    assert_match(/Scope model mismatch/, error.message)
  end

  def test_rejects_composite_primary_keys
    composite_class = Class.new(ActiveRecord::Base) do
      self.table_name = "query_users"
      self.primary_key = %w[id email]
    end

    error = assert_raises(ArgumentError) do
      intersect(composite_class.all, composite_class.all)
    end

    assert_match(/composite primary keys/, error.message)
  end

  # The injected-scope path (Query.call(scope:)) now intersects.

  def test_injected_scope_cannot_override_base_predicate
    query_class = build_query do
      scope { QueryUser.where(role: "admin") }
    end

    result = query_class.call(scope: QueryUser.where(role: "user"))

    assert_equal 0, result.count
  end

  def test_injected_scope_narrows
    query_class = build_query(scope_model: QueryUser) do
      prop? :role, String
      filter :role
    end

    result = query_class.call(scope: QueryUser.where(status: "active"), role: "user")

    assert_equal ["Bob"], result.map(&:name)
  end
end
