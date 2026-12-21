# frozen_string_literal: true

require "test_helper"

class TestQueryWith < Minitest::Test
  def setup
    setup_query_database
    seed_query_users
  end

  def user_query
    build_query(scope_model: QueryUser) do
      prop? :role, String
      prop? :status, String
      filter :role
      filter :status
      sort :name, :age, default: "name"
    end
  end

  def test_replaces_props_and_keeps_the_rest
    query = user_query.new(role: "user", status: "active", sort: "-age")
    copy = query.with(status: "inactive")

    assert_equal ["user", "inactive", "-age"], [copy.role, copy.status, copy.sort]
    assert_equal %w[Bob], query.resolve.map(&:name)
    assert_equal %w[Charlie], copy.resolve.map(&:name)
  end

  def test_nil_clears_a_prop
    copy = user_query.new(role: "user").with(role: nil)

    assert_nil copy.role
    assert_equal 3, copy.resolve.count
  end

  def test_replaces_the_sort
    query = user_query.new(sort: "-age")

    assert_equal "age", query.with(sort: "age").sort
    assert_equal "name", query.with(sort: nil).sort
  end

  def test_keeps_an_explicit_sort_separate_from_the_default
    query = user_query.new

    assert_equal({ sort: "name" }, query.with(role: nil).to_params)
  end

  def test_rejects_an_invalid_sort
    error = assert_raises(ArgumentError) { user_query.new.with(sort: "email") }
    assert_match(/Unknown sort: :email/, error.message)
  end

  def test_keeps_the_injected_scope
    query = user_query.new(scope: QueryUser.where(status: "active"))

    assert_equal %w[Alice Bob], query.with(role: nil).resolve.map(&:name)
    assert_equal %w[Bob], query.with(role: "user").resolve.map(&:name)
  end

  def test_rejects_scope
    query = user_query.new(scope: QueryUser.where(status: "active"))

    error = assert_raises(ArgumentError) { query.with(scope: QueryUser.all) }
    assert_match(/cannot replace the injected scope/, error.message)
  end

  def test_rejects_unknown_keys
    error = assert_raises(ArgumentError) { user_query.new.with(name: "Alice", page: 2) }
    assert_match(/unknown key\(s\) :name, :page/, error.message)
    assert_match(/Valid keys: :role, :status, :sort/, error.message)
  end

  def test_type_errors_surface_from_construction
    assert_raises(Literal::TypeError) { user_query.new.with(role: 1) }
  end

  def test_leaves_the_original_unchanged
    query = user_query.new(role: "admin")
    query.with(role: "user", sort: "-age")

    assert_equal ["admin", "name"], [query.role, query.sort]
  end

  def test_keeps_context_values_outside_the_context_block
    query_class = build_query(scope_model: QueryUser) do
      prop? :role, String
      prop? :status, String
      context :role
      filter :role
      filter :status
    end

    query = Dex.with_context(role: "user") { query_class.new }
    copy = query.with(status: "active")

    assert_equal "user", copy.role
    assert_equal %w[Bob], copy.resolve.map(&:name)
  end

  def test_with_is_a_reserved_prop_name
    error = assert_raises(ArgumentError) { build_query { prop :with, String } }
    assert_match(/reserved/, error.message)
  end

  def test_coercion_blocks_and_defaults_apply_once
    query_class = build_query(scope_model: QueryUser) do
      prop(:min_age, Integer) { |value| value * 10 }
      prop? :role, String
      prop :status, String, default: -> { "active" }
    end

    copy = query_class.new(min_age: 3).with(role: "user")
    assert_equal [30, "user", "active"], [copy.min_age, copy.role, copy.status]
    assert_equal 50, copy.with(min_age: 5).min_age
  end
end
