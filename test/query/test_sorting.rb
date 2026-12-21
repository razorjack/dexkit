# frozen_string_literal: true

require "test_helper"

class TestQuerySorting < Minitest::Test
  def setup
    setup_query_database
    seed_query_users(
      { name: "Charlie", email: "charlie@example.com", role: "user", age: 35, status: "active" },
      { name: "Alice", email: "alice@example.com", role: "admin", age: 30, status: "active" },
      { name: "Bob", email: "bob@example.com", role: "user", age: 25, status: "inactive" }
    )
  end

  def test_ascending_sort
    query_class = build_query(scope_model: QueryUser) do
      sort :name
    end

    result = query_class.call(sort: "name")
    assert_equal %w[Alice Bob Charlie], result.map(&:name)
  end

  def test_descending_sort
    query_class = build_query(scope_model: QueryUser) do
      sort :name
    end

    result = query_class.call(sort: "-name")
    assert_equal %w[Charlie Bob Alice], result.map(&:name)
  end

  def test_default_sort
    query_class = build_query(scope_model: QueryUser) do
      sort :name, default: "name"
    end

    result = query_class.call
    assert_equal %w[Alice Bob Charlie], result.map(&:name)
  end

  def test_default_sort_descending
    query_class = build_query(scope_model: QueryUser) do
      sort :name, default: "-name"
    end

    result = query_class.call
    assert_equal %w[Charlie Bob Alice], result.map(&:name)
  end

  def test_custom_sort_block
    query_class = build_query(scope_model: QueryUser) do
      sort(:newest) { |scope| scope.order(created_at: :desc) }
    end

    result = query_class.call(sort: "newest")
    assert_equal "Bob", result.first.name
  end

  def test_custom_sort_rejects_dash_prefix
    query_class = build_query(scope_model: QueryUser) do
      sort(:newest) { |scope| scope.order(created_at: :desc) }
    end

    err = assert_raises(ArgumentError) do
      query_class.call(sort: "-newest")
    end
    assert_match(/Custom sorts cannot/, err.message)
  end

  def test_unknown_sort_raises
    query_class = build_query(scope_model: QueryUser) do
      sort :name
    end

    err = assert_raises(ArgumentError) do
      query_class.call(sort: "email")
    end
    assert_match(/Unknown sort/, err.message)
  end

  def test_sort_validated_at_construction
    query_class = build_query(scope_model: QueryUser) do
      sort :name
      sort(:newest) { |scope| scope.order(created_at: :desc) }
    end

    err = assert_raises(ArgumentError) { query_class.new(sort: "bogus") }
    assert_match(/Unknown sort/, err.message)

    err = assert_raises(ArgumentError) { query_class.new(sort: "-newest") }
    assert_match(/Custom sorts cannot/, err.message)
  end

  def test_no_sort_no_order
    query_class = build_query(scope_model: QueryUser) do
      sort :name
    end

    result = query_class.call
    assert_equal 3, result.count
  end

  def test_multiple_column_sorts
    query_class = build_query(scope_model: QueryUser) do
      sort :name, :age, :created_at
    end

    result = query_class.call(sort: "age")
    assert_equal %w[Bob Alice Charlie], result.map(&:name)
  end

  def test_custom_sort_default
    query_class = build_query(scope_model: QueryUser) do
      sort(:newest, default: "newest") { |scope| scope.order(created_at: :desc) }
    end

    result = query_class.call
    assert_equal "Bob", result.first.name
  end

  def test_standalone_default_references_declared_sort
    query_class = build_query(scope_model: QueryUser) do
      sort :name
      sort default: "-name"
    end

    result = query_class.call
    assert_equal %w[Charlie Bob Alice], result.map(&:name)
  end

  def test_sort_without_columns_or_default_raises
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        sort
      end
    end
    assert_match(/at least one column name or a default/, err.message)
  end

  def test_sort_reader_returns_current_sort
    query_class = build_query(scope_model: QueryUser) do
      sort :name, default: "-name"
    end

    query = query_class.new(sort: "name")
    assert_equal "name", query.sort

    query_default = query_class.new
    assert_equal "-name", query_default.sort
  end

  # --- Compound (tiebreak) sorts ---

  def test_tiebreak_ascending
    query_class = build_query(scope_model: QueryUser) do
      sort :role, then: :name
    end

    # role asc: admin (Alice), user (Bob, Charlie) — name asc within group
    result = query_class.call(sort: "role")
    assert_equal %w[Alice Bob Charlie], result.map(&:name)
  end

  def test_tiebreak_descending_flips_whole_group
    query_class = build_query(scope_model: QueryUser) do
      sort :role, then: :name
    end

    # "-role" flips both columns: user desc-name (Charlie, Bob), then admin
    result = query_class.call(sort: "-role")
    assert_equal %w[Charlie Bob Alice], result.map(&:name)
  end

  def test_multi_column_tiebreak
    QueryUser.create!(name: "Dana", email: "dana@example.com", role: "user", age: 35, status: "active")

    query_class = build_query(scope_model: QueryUser) do
      sort :role, then: [:age, :name]
    end

    # role asc; within user: age asc, then name asc (Charlie & Dana both 35)
    result = query_class.call(sort: "role")
    assert_equal %w[Alice Bob Charlie Dana], result.map(&:name)
  end

  def test_default_pointing_at_compound_sort_applies_tiebreakers
    query_class = build_query(scope_model: QueryUser) do
      sort :role, then: :name, default: "role"
    end

    result = query_class.call
    assert_equal %w[Alice Bob Charlie], result.map(&:name)
  end

  def test_then_with_block_raises
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        sort(:relevance, then: :name) { |scope| scope.order(:name) }
      end
    end
    assert_match(/cannot combine `then:` with a block/, err.message)
  end

  def test_then_with_non_symbol_raises
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        sort :role, then: [123]
      end
    end
    assert_match(/must be non-blank Symbols or Strings/, err.message)
  end

  def test_then_with_multiple_primary_columns_raises
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        sort :role, :status, then: :name
      end
    end
    assert_match(/exactly one primary sort column/, err.message)
  end

  def test_then_without_a_column_raises
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        sort then: :name
      end
    end
    assert_match(/`then:` requires a sort column/, err.message)
  end

  # --- Direction-aware custom sort blocks ---

  def test_direction_aware_block_honors_ascending
    query_class = build_query(scope_model: QueryUser) do
      sort(:by_age) { |scope, descending| scope.order(age: descending ? :desc : :asc) }
    end

    result = query_class.call(sort: "by_age")
    assert_equal %w[Bob Alice Charlie], result.map(&:name)
  end

  def test_direction_aware_block_accepts_dash_prefix
    query_class = build_query(scope_model: QueryUser) do
      sort(:by_age) { |scope, descending| scope.order(age: descending ? :desc : :asc) }
    end

    result = query_class.call(sort: "-by_age")
    assert_equal %w[Charlie Alice Bob], result.map(&:name)
  end

  def test_direction_aware_block_as_default_with_dash
    query_class = build_query(scope_model: QueryUser) do
      sort(:by_age, default: "-by_age") do |scope, descending|
        scope.order(age: descending ? :desc : :asc)
      end
    end

    result = query_class.call
    assert_equal %w[Charlie Alice Bob], result.map(&:name)
  end

  def test_arity_one_block_still_rejects_dash_prefix
    query_class = build_query(scope_model: QueryUser) do
      sort(:newest) { |scope| scope.order(created_at: :desc) }
    end

    err = assert_raises(ArgumentError) { query_class.call(sort: "-newest") }
    assert_match(/Custom sorts cannot use the "-" prefix/, err.message)
    assert_match(/two parameters/, err.message)
  end

  def test_arity_one_block_rejects_dash_default
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        sort(:newest, default: "-newest") { |scope| scope.order(created_at: :desc) }
      end
    end
    assert_match(/Custom sorts cannot use the "-" prefix/, err.message)
  end

  # --- token isolation ---

  def test_default_sort_token_is_a_frozen_copy
    default = +"-name"
    query_class = build_query(scope_model: QueryUser) { sort :name, default: default }

    default.replace("name")
    assert_equal "-name", query_class.new.sort
    assert_raises(FrozenError) { query_class.new.to_params[:sort] << "x" }
    assert_equal %w[Charlie Bob Alice], query_class.call.map(&:name)
  end

  def test_explicit_sort_token_is_a_frozen_copy
    query_class = build_query(scope_model: QueryUser) { sort :name, :age }
    token = +"name"

    query = query_class.new(sort: token)
    token.replace("age")
    assert_equal "name", query.sort
    assert query.sort.frozen?
    refute token.frozen?
  end

  def test_tiebreak_columns_are_frozen
    query_class = build_query(scope_model: QueryUser) do
      sort :name, then: %i[id]
      sort :age
    end

    assert query_class._sort_registry[:name].tiebreak.frozen?
    assert query_class._sort_registry[:age].tiebreak.frozen?
  end

  # --- Scope order ---

  def test_column_sort_replaces_scope_order
    query_class = build_query do
      scope { QueryUser.order(:name) }
      sort :age, :status, default: "-age"
    end

    assert_equal %w[Charlie Alice Bob], query_class.call.map(&:name)
    assert_equal %w[Bob Alice Charlie], query_class.call(sort: "age").map(&:name)
  end

  def test_tiebreak_sort_replaces_scope_order
    query_class = build_query do
      scope { QueryUser.order(:name) }
      sort :status, then: :age
    end

    assert_equal %w[Alice Charlie Bob], query_class.call(sort: "status").map(&:name)
  end

  def test_scope_order_applies_without_a_sort
    query_class = build_query do
      scope { QueryUser.order(:name) }
      sort :age
    end

    assert_equal %w[Alice Bob Charlie], query_class.call.map(&:name)
  end

  # --- sort_name / sort_direction ---

  def test_sort_name_and_direction
    query_class = build_query(scope_model: QueryUser) do
      sort :name, :age, default: "-age"
      sort(:newest) { |scope| scope.order(created_at: :desc) }
    end

    assert_equal [:age, :desc], [query_class.new.sort_name, query_class.new.sort_direction]
    assert_equal [:name, :asc], [query_class.new(sort: "name").sort_name, query_class.new(sort: "name").sort_direction]
    assert_equal [:newest, :asc], [query_class.new(sort: "newest").sort_name, query_class.new(sort: "newest").sort_direction]
  end

  def test_sort_name_and_direction_are_nil_when_unsorted
    query = build_query(scope_model: QueryUser) { sort :name }.new

    assert_nil query.sort_name
    assert_nil query.sort_direction
  end

  def test_sort_name_and_direction_are_reserved_prop_names
    %i[sort_name sort_direction].each do |name|
      error = assert_raises(ArgumentError) { build_query { prop name, String } }
      assert_match(/reserved/, error.message)
    end
  end
end
