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
end
