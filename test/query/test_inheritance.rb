# frozen_string_literal: true

require "test_helper"

class TestQueryInheritance < Minitest::Test
  def setup
    setup_query_database
    seed_query_users
  end

  def test_subclass_inherits_filters
    parent = define_query(:BaseUserQuery, scope_model: QueryUser) do
      prop? :role, String
      filter :role
      sort :name
    end

    child = define_query(:ExtendedUserQuery, parent: parent) do
      prop? :status, String
      filter :status
    end

    result = child.call(role: "user", status: "active")
    assert_equal 1, result.count
    assert_equal "Bob", result.first.name
  end

  def test_subclass_inherits_sorts
    parent = define_query(:BaseUserQuery, scope_model: QueryUser) do
      sort :name, :age
    end

    child = define_query(:ExtendedUserQuery, parent: parent) do
      sort :email
    end

    assert_includes child.sorts, :name
    assert_includes child.sorts, :age
    assert_includes child.sorts, :email
  end

  def test_subclass_inherits_props
    parent = define_query(:BaseUserQuery, scope_model: QueryUser) do
      prop? :role, String
      filter :role
    end

    child = define_query(:ExtendedUserQuery, parent: parent) do
      prop? :status, String
      filter :status
    end

    query = child.new(role: "admin", status: "active")
    assert_equal "admin", query.role
    assert_equal "active", query.status
  end

  def test_scope_replaces_in_subclass
    parent = define_query(:BaseUserQuery) do
      scope { QueryUser.where(status: "active") }
    end

    child = define_query(:ExtendedUserQuery, parent: parent) do
      scope { QueryUser.where(status: "inactive") }
    end

    assert_equal 2, parent.call.count
    assert_equal 1, child.call.count
  end

  def test_subclass_inherits_default_sort
    parent = define_query(:BaseUserQuery, scope_model: QueryUser) do
      sort :name, default: "name"
    end

    child = define_query(:ExtendedUserQuery, parent: parent) do
      sort :age
    end

    result = child.call
    assert_equal %w[Alice Bob Charlie], result.map(&:name)
  end

  def test_subclass_overrides_inherited_filter
    parent = define_query(:BaseUserQuery, scope_model: QueryUser) do
      prop? :role, String
      filter :role
    end

    child = define_query(:ExtendedUserQuery, parent: parent) do
      filter(:role) { |scope, value| scope.where(role: value, status: "active") }
    end

    assert_equal 2, parent.call(role: "user").count
    assert_equal 1, child.call(role: "user").count
    assert_equal "Bob", child.call(role: "user").first.name
  end

  def test_subclass_overrides_inherited_default_sort
    parent = define_query(:BaseUserQuery, scope_model: QueryUser) do
      sort :name, default: "name"
    end

    child = define_query(:ExtendedUserQuery, parent: parent) do
      sort :age, default: "-name"
    end

    assert_equal %w[Alice Bob Charlie], parent.call.map(&:name)
    assert_equal %w[Charlie Bob Alice], child.call.map(&:name)
  end

  def test_filter_added_to_parent_after_subclass_is_visible
    parent = define_query(:BaseUserQuery, scope_model: QueryUser) do
      prop? :role, String
      prop? :status, String
      filter :role
    end

    child = define_query(:ExtendedUserQuery, parent: parent)
    parent.class_eval { filter :status }

    result = child.call(role: "user", status: "active")
    assert_equal ["Bob"], result.map(&:name)
  end

  def test_parent_unchanged_by_subclass
    parent = define_query(:BaseUserQuery, scope_model: QueryUser) do
      prop? :role, String
      filter :role
      sort :name
    end

    define_query(:ExtendedUserQuery, parent: parent) do
      prop? :status, String
      filter :status
      sort :email
    end

    assert_equal [:role], parent.filters
    assert_equal [:name], parent.sorts
  end

  # --- effective declarations ---

  def test_inherited_filter_follows_the_effective_prop_optionality
    parent = define_query(:BaseUserQuery, scope_model: QueryUser) do
      prop :name, String
      filter :name
    end
    child = define_query(:ExtendedUserQuery, parent: parent) { prop? :name, String }

    assert_equal 3, child.call.count
    assert_equal ["Bob"], child.call(name: "Bob").map(&:name)
  end

  def test_redeclared_sort_must_keep_the_inherited_default_valid
    parent = define_query(:BaseUserQuery, scope_model: QueryUser) do
      sort :name, default: "-name"
    end

    error = assert_raises(ArgumentError) { Class.new(parent) { sort(:name) { |scope| scope.order(:name) } } }
    assert_match(/invalidates the default sort "-name"/, error.message)

    same_declaration = Class.new(parent) { sort(:name, default: "name") { |scope| scope.order(:name) } }
    assert_equal "name", same_declaration.new.sort

    default_first = Class.new(parent) do
      sort default: "name"
      sort(:name) { |scope| scope.order(name: :desc) }
    end
    assert_equal %w[Charlie Bob Alice], default_first.call.map(&:name)

    direction_aware = Class.new(parent) { sort(:name) { |scope, desc| scope.order(name: desc ? :desc : :asc) } }
    assert_equal %w[Charlie Bob Alice], direction_aware.call.map(&:name)
  end
end
