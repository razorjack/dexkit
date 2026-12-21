# frozen_string_literal: true

require "test_helper"

class TestQueryFilters < Minitest::Test
  def setup
    setup_query_database
    seed_query_users
  end

  def test_eq_strategy
    query_class = build_query(scope_model: QueryUser) do
      prop? :role, String
      filter :role
    end

    result = query_class.call(role: "admin")
    assert_equal 1, result.count
    assert_equal "Alice", result.first.name
  end

  def test_not_eq_strategy
    query_class = build_query(scope_model: QueryUser) do
      prop? :role, String
      filter :role, :not_eq
    end

    result = query_class.call(role: "admin")
    assert_equal 2, result.count
  end

  def test_contains_strategy
    query_class = build_query(scope_model: QueryUser) do
      prop? :name, String
      filter :name, :contains
    end

    result = query_class.call(name: "li")
    assert_equal 2, result.count # Alice, Charlie
  end

  def test_starts_with_strategy
    query_class = build_query(scope_model: QueryUser) do
      prop? :name, String
      filter :name, :starts_with
    end

    result = query_class.call(name: "Al")
    assert_equal 1, result.count
    assert_equal "Alice", result.first.name
  end

  def test_ends_with_strategy
    query_class = build_query(scope_model: QueryUser) do
      prop? :name, String
      filter :name, :ends_with
    end

    result = query_class.call(name: "ob")
    assert_equal 1, result.count
    assert_equal "Bob", result.first.name
  end

  def test_gt_strategy
    query_class = build_query(scope_model: QueryUser) do
      prop? :age, Integer
      filter :age, :gt
    end

    result = query_class.call(age: 29)
    assert_equal 2, result.count # Alice (30), Charlie (35)
  end

  def test_gte_strategy
    query_class = build_query(scope_model: QueryUser) do
      prop? :age, Integer
      filter :age, :gte
    end

    result = query_class.call(age: 30)
    assert_equal 2, result.count # Alice (30), Charlie (35)
  end

  def test_lt_strategy
    query_class = build_query(scope_model: QueryUser) do
      prop? :age, Integer
      filter :age, :lt
    end

    result = query_class.call(age: 30)
    assert_equal 1, result.count
    assert_equal "Bob", result.first.name
  end

  def test_lte_strategy
    query_class = build_query(scope_model: QueryUser) do
      prop? :age, Integer
      filter :age, :lte
    end

    result = query_class.call(age: 30)
    assert_equal 2, result.count # Bob (25), Alice (30)
  end

  def test_in_strategy
    query_class = build_query(scope_model: QueryUser) do
      prop? :role, _Array(String)
      filter :role, :in
    end

    result = query_class.call(role: %w[admin user])
    assert_equal 3, result.count
  end

  def test_not_in_strategy
    query_class = build_query(scope_model: QueryUser) do
      prop? :role, _Array(String)
      filter :role, :not_in
    end

    result = query_class.call(role: %w[admin])
    assert_equal 2, result.count
  end

  def test_custom_filter_block
    query_class = build_query(scope_model: QueryUser) do
      prop? :search, String
      filter(:search) do |scope, value|
        sanitized = ActiveRecord::Base.sanitize_sql_like(value)
        scope.where("name LIKE ? OR email LIKE ?", "%#{sanitized}%", "%#{sanitized}%")
      end
    end

    result = query_class.call(search: "alice")
    assert_equal 1, result.count
    assert_equal "Alice", result.first.name
  end

  def test_nil_skip_for_optional_prop
    query_class = build_query(scope_model: QueryUser) do
      prop? :role, String
      filter :role
    end

    result = query_class.call
    assert_equal 3, result.count
  end

  def test_nil_skip_for_optional_block_filter
    query_class = build_query(scope_model: QueryUser) do
      prop? :search, String
      filter(:search) { |scope, _value| scope.where(role: "admin") }
    end

    result = query_class.call
    assert_equal 3, result.count
  end

  def test_custom_filter_block_returning_nil_preserves_scope
    query_class = build_query(scope_model: QueryUser) do
      prop? :search, String
      prop? :role, String
      filter(:search) { |scope, value| scope.where("name LIKE ?", "%#{value}%") if value.present? }
      filter :role
    end

    result = query_class.call(search: "", role: "admin")
    assert_equal 1, result.count
    assert_equal "Alice", result.first.name
  end

  def test_in_skip_on_nil
    query_class = build_query(scope_model: QueryUser) do
      prop? :role, _Array(String)
      filter :role, :in
    end

    result = query_class.call
    assert_equal 3, result.count
  end

  def test_in_skip_on_empty_array
    query_class = build_query(scope_model: QueryUser) do
      prop? :role, _Array(String)
      filter :role, :in
    end

    result = query_class.call(role: [])
    assert_equal 3, result.count
  end

  def test_block_filter_skips_an_empty_array_for_an_optional_prop
    calls = []
    query_class = build_query(scope_model: QueryUser) do
      prop? :roles, _Array(String)
      filter(:roles) do |scope, value|
        calls << value
        scope.where(role: value)
      end
    end

    assert_equal 3, query_class.call(roles: []).count
    assert_equal 3, query_class.from_serialized({ "roles" => [] }).resolve.count
    assert_empty calls
    assert_equal 1, query_class.call(roles: ["admin"]).count
    assert_equal [["admin"]], calls
  end

  def test_block_filter_receives_an_empty_array_for_a_required_prop
    query_class = build_query(scope_model: QueryUser) do
      prop :ids, _Array(Integer)
      filter(:ids) { |scope, value| scope.where(id: value) }
    end

    assert_equal 0, query_class.call(ids: []).count
    assert_equal 0, query_class.from_serialized({ "ids" => [] }).resolve.count
  end

  def test_block_filter_skips_an_empty_set
    query_class = build_query(scope_model: QueryUser) do
      prop? :roles, _Set(String)
      filter(:roles) { |scope, _value| scope.none }
    end

    assert_equal 3, query_class.call(roles: Set.new).count
    assert_equal 0, query_class.call(roles: Set["admin"]).count
  end

  def test_block_filter_receives_an_empty_string
    query_class = build_query(scope_model: QueryUser) do
      prop :role, String
      filter(:role) { |scope, value| scope.where(role: value) }
    end

    assert_equal 0, query_class.call(role: "").count
  end

  def test_not_in_skip_on_empty_array
    query_class = build_query(scope_model: QueryUser) do
      prop? :role, _Array(String)
      filter :role, :not_in
    end

    result = query_class.call(role: [])
    assert_equal 3, result.count
  end

  def test_column_mapping
    query_class = build_query(scope_model: QueryUser) do
      prop? :user_role, String
      filter :user_role, :eq, column: :role
    end

    result = query_class.call(user_role: "admin")
    assert_equal 1, result.count
    assert_equal "Alice", result.first.name
  end

  def test_like_wildcards_are_sanitized
    QueryUser.create!(name: "Test%User", email: "test@example.com", role: "user", age: 20, status: "active")

    query_class = build_query(scope_model: QueryUser) do
      prop? :name, String
      filter :name, :contains
    end

    result = query_class.call(name: "%")
    assert_equal 1, result.count
    assert_equal "Test%User", result.first.name
  end

  def test_interleaved_optional_prop_and_filter_declarations
    query_class = build_query(scope_model: QueryUser) do
      prop? :role, String
      filter :role
      prop? :status, String
      filter :status
    end

    result = query_class.call(role: "admin")
    assert_equal 1, result.count
    assert_equal "Alice", result.first.name
  end

  # --- Multi-column OR filtering (columns:) ---

  def test_contains_across_columns
    QueryUser.delete_all
    QueryUser.create!(name: "Alice", email: "ceo@corp.com", role: "admin", age: 30, status: "active")
    QueryUser.create!(name: "Bob", email: "alice@home.com", role: "user", age: 25, status: "active")
    QueryUser.create!(name: "Eve", email: "eve@corp.com", role: "user", age: 40, status: "active")

    query_class = build_query(scope_model: QueryUser) do
      prop? :q, String
      filter :q, :contains, columns: [:name, :email]
    end

    # "alice" matches Alice by name and Bob by email
    result = query_class.call(q: "alice")
    assert_equal %w[Alice Bob], result.map(&:name).sort
  end

  def test_eq_across_columns
    query_class = build_query(scope_model: QueryUser) do
      prop? :owner, String
      filter :owner, :eq, columns: [:name, :role]
    end

    # "user" matches Bob and Charlie by role; no row's name is "user"
    result = query_class.call(owner: "user")
    assert_equal %w[Bob Charlie], result.map(&:name).sort
  end

  def test_in_across_columns
    query_class = build_query(scope_model: QueryUser) do
      prop? :tokens, _Array(String)
      filter :tokens, :in, columns: [:name, :role]
    end

    # role IN (admin) => Alice; name IN (Bob) => Bob
    result = query_class.call(tokens: %w[admin Bob])
    assert_equal %w[Alice Bob], result.map(&:name).sort
  end

  def test_columns_combined_with_another_filter
    QueryUser.delete_all
    QueryUser.create!(name: "Alice", email: "ceo@corp.com", role: "admin", age: 30, status: "active")
    QueryUser.create!(name: "Bob", email: "alice@home.com", role: "user", age: 25, status: "active")
    QueryUser.create!(name: "Carol", email: "alice@work.com", role: "user", age: 40, status: "inactive")

    query_class = build_query(scope_model: QueryUser) do
      prop? :q, String
      prop? :status, String
      filter :q, :contains, columns: [:name, :email]
      filter :status
    end

    # "alice" hits Alice (name), Bob + Carol (email); status active drops Carol
    result = query_class.call(q: "alice", status: "active")
    assert_equal %w[Alice Bob], result.map(&:name).sort
  end

  def test_columns_wildcards_sanitized_per_column
    QueryUser.delete_all
    QueryUser.create!(name: "Pct%Name", email: "clean@example.com", role: "user", age: 1, status: "active")
    QueryUser.create!(name: "Clean", email: "pct%@example.com", role: "user", age: 2, status: "active")
    QueryUser.create!(name: "Other", email: "other@example.com", role: "user", age: 3, status: "active")

    query_class = build_query(scope_model: QueryUser) do
      prop? :q, String
      filter :q, :contains, columns: [:name, :email]
    end

    result = query_class.call(q: "%")
    assert_equal %w[Clean Pct%Name], result.map(&:name).sort
  end

  def test_columns_nil_value_skips
    query_class = build_query(scope_model: QueryUser) do
      prop? :q, String
      filter :q, :contains, columns: [:name, :email]
    end

    assert_equal 3, query_class.call.count
  end

  def test_columns_in_skips_empty_array
    query_class = build_query(scope_model: QueryUser) do
      prop? :tokens, _Array(String)
      filter :tokens, :in, columns: [:name, :role]
    end

    assert_equal 3, query_class.call(tokens: []).count
  end

  def test_columns_rejects_not_eq
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        prop? :owner, String
        filter :owner, :not_eq, columns: [:name, :email]
      end
    end
    assert_match(/cannot use strategy :not_eq with columns:/, err.message)
    assert_match(/custom block/, err.message)
  end

  def test_columns_rejects_not_in
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        prop? :owner, _Array(String)
        filter :owner, :not_in, columns: [:name, :email]
      end
    end
    assert_match(/cannot use strategy :not_in with columns:/, err.message)
  end

  def test_columns_plus_column_raises
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        prop? :q, String
        filter :q, :contains, column: :name, columns: [:name, :email]
      end
    end
    assert_match(/cannot combine column: with columns:/, err.message)
  end

  def test_columns_plus_block_raises
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        prop? :q, String
        filter(:q, columns: [:name, :email]) { |scope, _value| scope }
      end
    end
    assert_match(/cannot combine a block/, err.message)
  end

  def test_empty_columns_raises
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        prop? :q, String
        filter :q, :contains, columns: []
      end
    end
    assert_match(/non-empty array/, err.message)
  end

  def test_non_symbol_columns_raises
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        prop? :q, String
        filter :q, :contains, columns: [123]
      end
    end
    assert_match(/must be non-blank Symbols or Strings/, err.message)
  end

  def test_filter_columns_are_frozen
    columns = %i[name email]
    query_class = build_query(scope_model: QueryUser) do
      prop? :search, String
      filter :search, :contains, columns: columns
    end

    columns << :role
    assert_equal %i[name email], query_class._filter_registry[:search].columns
    assert query_class._filter_registry[:search].columns.frozen?
  end

  # --- private and overridden readers ---

  def test_private_reader_props_filter_and_round_trip_through_to_params
    query_class = build_query(scope_model: QueryUser) do
      prop? :role, String, reader: :private
      prop? :status, String, reader: false
      filter :role
      filter :status
    end

    query = query_class.new(role: "admin", status: "active")
    assert_equal %w[Alice], query.resolve.map(&:name)
    assert_equal({ role: "admin", status: "active" }, query.to_params)
    refute query.respond_to?(:role)
  end

  def test_overridden_reader_value_is_filtered
    query_class = build_query(scope_model: QueryUser) do
      prop? :role, String, reader: :private
      filter :role

      private def role = super&.downcase
    end

    assert_equal %w[Alice], query_class.call(role: "ADMIN").map(&:name)
    assert_equal({ role: "admin" }, query_class.new(role: "ADMIN").to_params)
  end
end
