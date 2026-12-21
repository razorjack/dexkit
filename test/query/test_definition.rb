# frozen_string_literal: true

require "test_helper"

class TestQueryDefinition < Minitest::Test
  def setup
    setup_query_database
  end

  def test_scope_declaration
    query_class = build_query(scope_model: QueryUser)

    assert query_class._scope_block
  end

  def test_scope_requires_block
    assert_raises(ArgumentError) do
      build_query do
        scope
      end
    end
  end

  def test_reserved_prop_names_rejected
    %i[scope sort resolve call from_params to_params param_key
      to_model to_key to_param to_partial_path].each do |name|
      assert_raises(ArgumentError, "Expected :#{name} to be rejected") do
        build_query(scope_model: QueryUser) do
          prop name, String
        end
      end
    end
  end

  def test_filter_requires_declared_prop
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        filter :name
      end
    end
    assert_match(/requires a prop/, err.message)
  end

  def test_filter_rejects_unknown_strategy
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        prop? :name, String
        filter :name, :fuzzy
      end
    end
    assert_match(/Unknown filter strategy/, err.message)
  end

  def test_filter_rejects_duplicate
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        prop? :name, String
        filter :name
        filter :name
      end
    end
    assert_match(/already declared/, err.message)
  end

  def test_block_filter_requires_single_name
    query_class = build_query(scope_model: QueryUser) do
      prop? :name, String
      filter(:name) { |scope, _value| scope }
    end

    assert query_class._filter_registry.key?(:name)
  end

  def test_filter_rejects_block_combined_with_strategy
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        prop? :name, String
        filter(:name, :contains) { |scope, _value| scope }
      end
    end
    assert_match(/cannot combine a block/, err.message)
  end

  def test_filter_rejects_block_combined_with_column
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        prop? :name, String
        filter(:name, column: :other) { |scope, _value| scope }
      end
    end
    assert_match(/cannot combine a block/, err.message)
  end

  def test_sort_rejects_duplicate
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        sort :name
        sort :name
      end
    end
    assert_match(/already declared/, err.message)
  end

  def test_sort_default_references_declared_sort
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        sort :name, default: "-created_at"
      end
    end
    assert_match(/unknown sort/, err.message)
  end

  def test_multiple_defaults_rejected
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        sort :name, default: "name"
        sort :email, default: "email"
      end
    end
    assert_match(/already set/, err.message)
  end

  def test_filters_introspection
    query_class = build_query(scope_model: QueryUser) do
      prop? :name, String
      prop? :role, String
      filter :name, :contains
      filter :role
    end

    assert_equal %i[name role], query_class.filters
  end

  def test_sorts_introspection
    query_class = build_query(scope_model: QueryUser) do
      sort :name, :created_at
    end

    assert_equal %i[name created_at], query_class.sorts
  end

  def test_tiebreak_columns_are_not_selectable_sorts
    query_class = build_query(scope_model: QueryUser) do
      sort :role, then: [:age, :name]
      sort :email
    end

    assert_equal %i[role email], query_class.sorts
    refute Dex::Query::Sorting.valid?(query_class, "age")
    assert Dex::Query::Sorting.valid?(query_class, "role")
    assert Dex::Query::Sorting.valid?(query_class, "-role")
  end

  def test_export_unaffected_by_multi_column_and_tiebreak
    query_class = build_query(scope_model: QueryUser) do
      prop? :q, String
      filter :q, :contains, columns: [:name, :email]
      sort :role, then: :name
    end

    exported = query_class.to_h
    assert_equal %i[q], exported[:filters]
    assert_equal %i[role], exported[:sorts]
  end

  # --- prescriptive and atomic declarations ---

  def test_filter_and_sort_names_must_be_symbols_or_strings
    [42, nil, "", " "].each do |bad|
      error = assert_raises(ArgumentError) { build_query { filter bad } }
      assert_match(/filter name must be a non-blank Symbol or String/, error.message)

      error = assert_raises(ArgumentError) { build_query { sort bad } }
      assert_match(/sort name must be a non-blank Symbol or String/, error.message)
    end
  end

  def test_sort_names_cannot_start_with_a_dash
    error = assert_raises(ArgumentError) { build_query { sort :"-name" } }
    assert_match(/must not start with "-"/, error.message)
    assert_match(/sort :name/, error.message)
  end

  def test_filter_column_must_be_a_name
    error = assert_raises(ArgumentError) do
      build_query do
        prop? :name, String
        filter :name, column: 42
      end
    end
    assert_match(/column: must be a non-blank Symbol or String, got 42/, error.message)
  end

  def test_filter_rejects_string_strategy_and_false_columns
    error = assert_raises(ArgumentError) do
      build_query do
        prop? :name, String
        filter :name, "eq"
      end
    end
    assert_match(/Unknown filter strategy: "eq"/, error.message)

    error = assert_raises(ArgumentError) do
      build_query do
        prop? :name, String
        filter :name, columns: false
      end
    end
    assert_match(/columns: must be a non-empty array/, error.message)
  end

  def test_false_is_not_an_omitted_filter_strategy
    query = build_query { prop? :name, String }

    error = assert_raises(ArgumentError) { query.filter :name, false }
    assert_match(/Unknown filter strategy: false/, error.message)
    error = assert_raises(ArgumentError) { query.filter :name, false, columns: [:name, :email] }
    assert_match(/cannot use strategy false/, error.message)
    assert_empty query.filters
  end

  def test_sort_default_must_name_a_sort
    [false, 42, "", "-"].each do |bad|
      error = assert_raises(ArgumentError) { build_query { sort :name, default: bad } }
      assert_match(/default: must name a declared sort/, error.message)
    end
  end

  def test_rejected_sort_declaration_registers_nothing
    query_class = build_query(scope_model: QueryUser) { sort :name }

    assert_raises(ArgumentError) { query_class.sort :age, :email, default: :unknown }
    assert_raises(ArgumentError) { query_class.sort :age, :name }
    assert_raises(ArgumentError) { query_class.sort :age, :age }
    assert_equal [:name], query_class.sorts
    assert_nil query_class.new.sort

    query_class.sort :age, :email, default: "-age"
    assert_equal %i[name age email], query_class.sorts
    assert_equal "-age", query_class.new.sort
  end

  def test_param_key_and_sort_param_reject_wrong_types
    [false, 42, " "].each do |bad|
      error = assert_raises(ArgumentError) { build_query { param_key bad } }
      assert_match(/param_key must not be blank/, error.message)
    end

    error = assert_raises(ArgumentError) { build_query { sort_param direction: " " } }
    assert_match(/must not be blank/, error.message)
  end

  def test_rejected_prop_keeps_previous_coercion_and_description
    hook = ->(value) { value.upcase }
    query_class = build_query(scope_model: QueryUser) do
      prop? :role, String, desc: "Role", coerce: hook
      filter :role
    end

    child = Class.new(query_class)

    assert_raises(Literal::ArgumentError) do
      child.prop? :role, String, desc: "Changed", coerce: ->(v) { v }, reader: :bogus
    end
    assert_raises(ArgumentError) { child.prop? :role, 42, desc: "Changed", coerce: ->(v) { v } }

    assert_same hook, child._coercion_for(:role)
    assert_equal "Role", child.prop_descriptions[:role]

    child.prop? :role, String, desc: "Corrected"
    assert_nil child._coercion_for(:role)
    assert_equal "Corrected", child.prop_descriptions[:role]
    assert_same hook, query_class._coercion_for(:role)
  end

  def test_sort_param_cannot_collide_with_sort_or_a_prop
    error = assert_raises(ArgumentError) { build_query { sort_param direction: :sort } }
    assert_match(/sort_param direction: :sort collides with the sort param/, error.message)

    query_class = build_query { prop? :direction, String }
    error = assert_raises(ArgumentError) { query_class.sort_param direction: :direction }
    assert_match(/collides with prop :direction/, error.message)
    assert_nil query_class.sort_param

    child = Class.new(build_query { sort_param direction: :dir })
    error = assert_raises(ArgumentError) { child.prop? :dir, String }
    assert_match(/prop :dir collides with `sort_param direction: :dir`/, error.message)
    refute child.literal_properties.any? { |prop| prop.name == :dir }
  end
end
