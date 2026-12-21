# frozen_string_literal: true

require "test_helper"
require "action_controller"

class TestQueryMongoidBackend < Minitest::Test
  def setup
    setup_mongoid_query_database
    seed_query_users
  end

  def test_call_returns_mongoid_criteria
    query_class = build_query do
      scope { MongoQueryUser.all }
    end

    result = query_class.call
    assert_kind_of Mongoid::Criteria, result
    assert_equal 3, result.count
  end

  def test_backend_auto_detects_mongoid_adapter
    adapter = Dex::Query::Backend.adapter_for(MongoQueryUser.all)
    assert_equal Dex::Query::Backend::MongoidAdapter, adapter
  end

  def test_eq_and_not_eq_strategies
    query_class = build_query do
      scope { MongoQueryUser.all }
      prop? :role, String
      filter :role
    end

    admin_result = query_class.call(role: "admin")
    assert_equal ["Alice"], admin_result.map(&:name)

    query_class_not_eq = build_query do
      scope { MongoQueryUser.all }
      prop? :role, String
      filter :role, :not_eq
    end

    not_admin = query_class_not_eq.call(role: "admin")
    assert_equal %w[Bob Charlie], not_admin.map(&:name).sort
  end

  def test_string_strategies_are_case_insensitive
    contains_query = build_query do
      scope { MongoQueryUser.all }
      prop? :name, String
      filter :name, :contains
    end

    contains_result = contains_query.call(name: "AL")
    assert_equal ["Alice"], contains_result.map(&:name)

    starts_with_query = build_query do
      scope { MongoQueryUser.all }
      prop? :name, String
      filter :name, :starts_with
    end

    starts_with_result = starts_with_query.call(name: "ch")
    assert_equal ["Charlie"], starts_with_result.map(&:name)

    ends_with_query = build_query do
      scope { MongoQueryUser.all }
      prop? :name, String
      filter :name, :ends_with
    end

    ends_with_result = ends_with_query.call(name: "OB")
    assert_equal ["Bob"], ends_with_result.map(&:name)
  end

  def test_comparison_strategies
    gt_query = build_query do
      scope { MongoQueryUser.all }
      prop? :age, Integer
      filter :age, :gt
    end
    assert_equal %w[Alice Charlie], gt_query.call(age: 29).map(&:name).sort

    gte_query = build_query do
      scope { MongoQueryUser.all }
      prop? :age, Integer
      filter :age, :gte
    end
    assert_equal %w[Alice Charlie], gte_query.call(age: 30).map(&:name).sort

    lt_query = build_query do
      scope { MongoQueryUser.all }
      prop? :age, Integer
      filter :age, :lt
    end
    assert_equal ["Bob"], lt_query.call(age: 30).map(&:name)

    lte_query = build_query do
      scope { MongoQueryUser.all }
      prop? :age, Integer
      filter :age, :lte
    end
    assert_equal %w[Alice Bob], lte_query.call(age: 30).map(&:name).sort
  end

  def test_in_and_not_in_strategies
    in_query = build_query do
      scope { MongoQueryUser.all }
      prop? :role, _Array(String)
      filter :role, :in
    end
    assert_equal 3, in_query.call(role: %w[admin user]).count

    not_in_query = build_query do
      scope { MongoQueryUser.all }
      prop? :role, _Array(String)
      filter :role, :not_in
    end
    assert_equal %w[Bob Charlie], not_in_query.call(role: ["admin"]).map(&:name).sort
  end

  def test_contains_escapes_regex_metacharacters
    MongoQueryUser.create!(name: "Test%User", email: "test@example.com", role: "user", age: 20, status: "active")

    query_class = build_query do
      scope { MongoQueryUser.all }
      prop? :name, String
      filter :name, :contains
    end

    result = query_class.call(name: "%")
    assert_equal ["Test%User"], result.map(&:name)
  end

  def test_sorting_and_default_sort
    query_class = build_query do
      scope { MongoQueryUser.all }
      sort :name, :age, default: "-name"
    end

    ascending = query_class.call(sort: "age")
    assert_equal %w[Bob Alice Charlie], ascending.map(&:name)

    descending = query_class.call(sort: "-name")
    assert_equal %w[Charlie Bob Alice], descending.map(&:name)

    default_sorted = query_class.call
    assert_equal %w[Charlie Bob Alice], default_sorted.map(&:name)
  end

  def test_custom_sort_block
    query_class = build_query do
      scope { MongoQueryUser.all }
      sort(:newest) { |scope| scope.order_by(created_at: :desc) }
    end

    result = query_class.call(sort: "newest")
    assert_equal "Bob", result.first.name
  end

  def test_scope_injection_merges_mongoid_criteria
    query_class = build_query do
      scope { MongoQueryUser.all }
      prop? :role, String
      filter :role
    end

    injected = MongoQueryUser.where(status: "active")
    result = query_class.call(scope: injected, role: "user")

    assert_equal ["Bob"], result.map(&:name)
  end

  def test_intersect_scopes_conflicting_predicates_intersect_to_empty
    base = MongoQueryUser.where(role: "admin")
    scoped = MongoQueryUser.where(role: "user")

    result = Dex::Query::Backend.intersect_scopes(base, scoped)
    assert_equal 0, result.count
  end

  def test_intersect_scopes_narrows_with_explicit_and
    base = MongoQueryUser.where(status: "active")
    scoped = MongoQueryUser.where(role: "user")

    result = Dex::Query::Backend.intersect_scopes(base, scoped)
    assert_equal ["Bob"], result.map(&:name)
  end

  def test_injected_scope_cannot_override_base_predicate
    query_class = build_query do
      scope { MongoQueryUser.where(role: "admin") }
    end

    result = query_class.call(scope: MongoQueryUser.where(role: "user"))

    assert_equal 0, result.count
  end

  def test_filter_block_cannot_replace_injected_scope
    query_class = build_query do
      scope { MongoQueryUser.all }
      prop? :status, String
      filter(:status) { |_scope, value| MongoQueryUser.where(status: value) }
    end

    result = query_class.call(scope: MongoQueryUser.where(role: "user"), status: "active")

    assert_equal ["Bob"], result.map(&:name)
  end

  def test_scope_injection_validates_queryable_scope
    query_class = build_query do
      scope { MongoQueryUser.all }
    end

    error = assert_raises(ArgumentError) do
      query_class.call(scope: "not a criteria")
    end

    assert_match(/Injected scope must be a queryable scope/, error.message)
  end

  def test_from_params_coercion_and_sorting
    query_class = define_query(:MongoUserSearch) do
      scope { MongoQueryUser.all }
      prop? :age, Integer
      prop? :role, String
      filter :age, :gte
      filter :role
      sort :name
    end

    params = ActionController::Parameters.new(mongo_user_search: { age: "30", role: "user", sort: "-name" })
    result = query_class.from_params(params).resolve

    assert_equal ["Charlie"], result.map(&:name)
  end

  def test_columns_contains_or_matches_across_columns
    MongoQueryUser.create!(name: "Zoe", email: "alice@work.com", role: "user", age: 50, status: "active")

    query_class = build_query do
      scope { MongoQueryUser.all }
      prop? :q, String
      filter :q, :contains, columns: [:name, :email]
    end

    # "alice" matches Alice (name) and Zoe (email)
    assert_equal %w[Alice Zoe], query_class.call(q: "alice").map(&:name).sort
  end

  def test_columns_eq_or
    query_class = build_query do
      scope { MongoQueryUser.all }
      prop? :owner, String
      filter :owner, :eq, columns: [:name, :role]
    end

    assert_equal %w[Bob Charlie], query_class.call(owner: "user").map(&:name).sort
  end

  def test_columns_in_or
    query_class = build_query do
      scope { MongoQueryUser.all }
      prop? :tokens, _Array(String)
      filter :tokens, :in, columns: [:name, :role]
    end

    # role IN (admin) => Alice; name IN (Bob) => Bob
    assert_equal %w[Alice Bob], query_class.call(tokens: %w[admin Bob]).map(&:name).sort
  end

  def test_columns_combined_with_another_filter
    MongoQueryUser.create!(name: "Zoe", email: "alice@work.com", role: "user", age: 50, status: "inactive")

    query_class = build_query do
      scope { MongoQueryUser.all }
      prop? :q, String
      prop? :status, String
      filter :q, :contains, columns: [:name, :email]
      filter :status
    end

    # "alice" => Alice (active) + Zoe (inactive); status active drops Zoe
    assert_equal ["Alice"], query_class.call(q: "alice", status: "active").map(&:name)
  end

  def test_columns_wildcards_escaped_per_column
    MongoQueryUser.create!(name: "Pct%Name", email: "clean@example.com", role: "user", age: 1, status: "active")
    MongoQueryUser.create!(name: "Clean", email: "pct%@example.com", role: "user", age: 2, status: "active")

    query_class = build_query do
      scope { MongoQueryUser.all }
      prop? :q, String
      filter :q, :contains, columns: [:name, :email]
    end

    assert_equal %w[Clean Pct%Name], query_class.call(q: "%").map(&:name).sort
  end

  def test_compound_sort_with_tiebreak
    query_class = build_query do
      scope { MongoQueryUser.all }
      sort :role, then: :name
    end

    # role asc: admin (Alice), user (Bob, Charlie) by name asc
    assert_equal %w[Alice Bob Charlie], query_class.call(sort: "role").map(&:name)
    assert_equal %w[Charlie Bob Alice], query_class.call(sort: "-role").map(&:name)
  end

  def test_direction_aware_sort_block
    query_class = build_query do
      scope { MongoQueryUser.all }
      sort(:by_age) { |scope, descending| scope.order_by(age: descending ? :desc : :asc) }
    end

    assert_equal %w[Bob Alice Charlie], query_class.call(sort: "by_age").map(&:name)
    assert_equal %w[Charlie Alice Bob], query_class.call(sort: "-by_age").map(&:name)
  end

  def test_column_sort_replaces_scope_order
    query_class = build_query do
      scope { MongoQueryUser.order_by(name: :asc) }
      sort :age, then: :name
    end

    assert_equal %w[Alice Bob Charlie], query_class.call.map(&:name)
    assert_equal %w[Charlie Alice Bob], query_class.call(sort: "-age").map(&:name)
  end

  def test_injected_none_returns_no_records
    query_class = build_query do
      scope { MongoQueryUser.all }
      prop? :role, String
      filter :role
    end

    query = query_class.new(scope: MongoQueryUser.none)
    assert_empty query.resolve.to_a
    assert_empty query.with(role: "user").resolve.to_a
  end

  private

  def seed_query_users
    # Explicit created_at: BSON stores milliseconds, so back-to-back creates can tie.
    now = Time.now
    MongoQueryUser.create!(name: "Charlie", email: "charlie@example.com", role: "user", age: 35, status: "inactive", created_at: now - 2)
    MongoQueryUser.create!(name: "Alice", email: "alice@example.com", role: "admin", age: 30, status: "active", created_at: now - 1)
    MongoQueryUser.create!(name: "Bob", email: "bob@example.com", role: "user", age: 25, status: "active", created_at: now)
  end
end
