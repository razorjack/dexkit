# frozen_string_literal: true

require "test_helper"
require "action_controller"

class TestQueryFromParams < Minitest::Test
  def setup
    setup_query_database
    seed_query_users
  end

  def test_extracts_from_nested_param_key
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :role, String
      filter :role
    end

    params = ActionController::Parameters.new(user_search: { role: "admin" })
    result = query_class.from_params(params).resolve
    assert_equal 1, result.count
    assert_equal "Alice", result.first.name
  end

  def test_strips_blanks_for_optional_props
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :role, String
      filter :role
    end

    params = ActionController::Parameters.new(user_search: { role: "" })
    query = query_class.from_params(params)
    assert_nil query.role
  end

  def test_compacts_array_blanks
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :role, _Array(String)
      filter :role, :in
    end

    params = ActionController::Parameters.new(user_search: { role: ["admin", ""] })
    query = query_class.from_params(params)
    assert_equal ["admin"], query.role
  end

  def test_coerces_optional_integer_array_elements
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :ages, _Array(Integer)
      filter(:ages) { |scope, value| scope.where(age: value) }
    end

    params = ActionController::Parameters.new(user_search: { ages: ["25", "30", ""] })
    query = query_class.from_params(params)
    assert_equal [25, 30], query.ages
  end

  def test_index_keyed_array_params
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :ages, _Array(Integer)
      filter(:ages) { |scope, value| scope.where(age: value) }
    end

    params = ActionController::Parameters.new(
      user_search: { ages: { "0" => "25", "1" => "30" } }
    )
    query = query_class.from_params(params)
    assert_equal [25, 30], query.ages
  end

  def test_coerces_integer
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :age, Integer
      filter :age, :gte
    end

    params = ActionController::Parameters.new(user_search: { age: "25" })
    result = query_class.from_params(params).resolve
    assert_equal 3, result.count
  end

  def test_coerces_date
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :since, Date
      filter(:since) { |scope, value| scope.where("created_at >= ?", value) }
    end

    params = ActionController::Parameters.new(user_search: { since: "2020-01-01" })
    query = query_class.from_params(params)
    assert_kind_of Date, query.since
  end

  def test_drops_uncoercible_to_nil
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :age, Integer
      filter :age
    end

    params = ActionController::Parameters.new(user_search: { age: "not_a_number" })
    query = query_class.from_params(params)
    assert_nil query.age
  end

  def test_keyword_overrides
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :role, String
      filter :role
    end

    params = ActionController::Parameters.new(user_search: { role: "user" })
    result = query_class.from_params(params, role: "admin").resolve
    assert_equal 1, result.count
    assert_equal "Alice", result.first.name
  end

  def test_sort_override_wins_over_params
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      sort :name, :age
    end

    params = ActionController::Parameters.new(user_search: { sort: "age" })
    result = query_class.from_params(params, sort: "-name").resolve
    assert_equal %w[Charlie Bob Alice], result.map(&:name)
  end

  def test_scope_passed_through
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :role, String
      filter :role
    end

    injected = QueryUser.where(status: "active")
    params = ActionController::Parameters.new(user_search: { role: "user" })
    result = query_class.from_params(params, scope: injected).resolve
    assert_equal 1, result.count
    assert_equal "Bob", result.first.name
  end

  def test_sort_extracted_from_params
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      sort :name, :age
    end

    params = ActionController::Parameters.new(user_search: { sort: "-name" })
    result = query_class.from_params(params).resolve
    assert_equal %w[Charlie Bob Alice], result.map(&:name)
  end

  def test_invalid_sort_falls_back_to_default
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      sort :name, default: "name"
    end

    params = ActionController::Parameters.new(user_search: { sort: "bogus" })
    result = query_class.from_params(params).resolve
    assert_equal %w[Alice Bob Charlie], result.map(&:name)
  end

  def test_dash_prefix_on_custom_sort_falls_back_to_default
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      sort :name, default: "name"
      sort(:newest) { |scope| scope.order(created_at: :desc) }
    end

    params = ActionController::Parameters.new(user_search: { sort: "-newest" })
    result = query_class.from_params(params).resolve
    assert_equal %w[Alice Bob Charlie], result.map(&:name)
  end

  def test_coerces_integer_with_leading_zero
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :age, Integer
      filter :age, :gte
    end

    params = ActionController::Parameters.new(user_search: { age: "08" })
    query = query_class.from_params(params)
    assert_equal 8, query.age
  end

  def test_plain_hash_params
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :role, String
      filter :role
    end

    params = { "user_search" => { "role" => "admin" } }
    result = query_class.from_params(params).resolve
    assert_equal 1, result.count
  end

  def test_custom_param_key_in_from_params
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      param_key :q
      prop? :role, String
      filter :role
    end

    params = ActionController::Parameters.new(q: { role: "admin" })
    result = query_class.from_params(params).resolve
    assert_equal 1, result.count
  end

  def test_scalar_nested_param_treated_as_empty
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :role, String
      filter :role
    end

    params = ActionController::Parameters.new(user_search: "foo")
    result = query_class.from_params(params).resolve
    assert_equal 3, result.count
  end

  def test_ref_props_excluded_from_params
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :project, _Ref(QueryUser)
    end

    params = ActionController::Parameters.new(user_search: { project: "1" })
    query = query_class.from_params(params)
    assert_nil query.project
  end

  def test_blank_input_overrides_prop_default_to_nil
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :role, String, default: "user"
      filter :role
    end

    params = ActionController::Parameters.new(user_search: { role: "" })
    query = query_class.from_params(params)
    assert_nil query.role

    result = query.resolve
    assert_equal 3, result.count
  end

  def test_absent_param_preserves_prop_default
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :role, String, default: "user"
      filter :role
    end

    query = query_class.from_params(ActionController::Parameters.new)
    assert_equal "user", query.role

    result = query.resolve
    assert_equal 2, result.count
  end

  # --- Two-param sort mode (sort_param direction:) ---

  def test_direction_desc_produces_signed_token
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      sort_param direction: :direction
      sort :name, :age
    end

    params = ActionController::Parameters.new(user_search: { sort: "name", direction: "desc" })
    assert_equal "-name", query_class.from_params(params).sort
  end

  def test_direction_asc_produces_bare_token
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      sort_param direction: :direction
      sort :name
    end

    params = ActionController::Parameters.new(user_search: { sort: "name", direction: "ASC" })
    assert_equal "name", query_class.from_params(params).sort
  end

  def test_direction_absent_produces_bare_token
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      sort_param direction: :direction
      sort :name
    end

    params = ActionController::Parameters.new(user_search: { sort: "name" })
    assert_equal "name", query_class.from_params(params).sort
  end

  def test_invalid_direction_is_ignored
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      sort_param direction: :direction
      sort :name
    end

    params = ActionController::Parameters.new(user_search: { sort: "name", direction: "sideways" })
    assert_equal "name", query_class.from_params(params).sort
  end

  def test_direction_has_no_effect_without_sort
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      sort_param direction: :direction
      sort :name, default: "name"
    end

    params = ActionController::Parameters.new(user_search: { direction: "desc" })
    assert_equal "name", query_class.from_params(params).sort
  end

  def test_direction_on_non_directional_custom_sort_falls_back_to_default
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      sort_param direction: :direction
      sort :name, default: "name"
      sort(:newest) { |scope| scope.order(created_at: :desc) }
    end

    # "-newest" is invalid (custom block bakes its direction), so it drops to default
    params = ActionController::Parameters.new(user_search: { sort: "newest", direction: "desc" })
    assert_equal "name", query_class.from_params(params).sort
  end

  def test_direction_on_direction_aware_custom_sort_signs_the_token
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      sort_param direction: :direction
      sort(:by_age) { |scope, descending| scope.order(age: descending ? :desc : :asc) }
    end

    params = ActionController::Parameters.new(user_search: { sort: "by_age", direction: "desc" })
    assert_equal "-by_age", query_class.from_params(params).sort
  end

  def test_sort_param_rejects_non_symbol_direction
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) { sort_param direction: 123 }
    end
    assert_match(/must be a Symbol or String/, err.message)
  end

  def test_sort_param_rejects_blank_direction
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) { sort_param direction: "" }
    end
    assert_match(/must not be blank/, err.message)
  end

  def test_sort_param_inherited_by_subclass
    parent = define_query(:ParentSearch, scope_model: QueryUser) do
      sort_param direction: :direction
      sort :name
    end
    child = define_query(:ChildSearch, parent: parent, scope_model: QueryUser)

    params = ActionController::Parameters.new(child_search: { sort: "name", direction: "desc" })
    assert_equal "-name", child.from_params(params).sort
  end

  # --- per-value conversion ---

  def test_malformed_scalar_is_dropped_so_the_default_applies
    query_class = build_query(scope_model: QueryUser) do
      prop :status, String, default: "active"
      prop :min_age, Integer, default: 18
      prop? :age, Integer
    end

    query = query_class.from_params({ status: ["x"], min_age: "abc", age: [25] })
    assert_equal "active", query.status
    assert_equal 18, query.min_age
    assert_nil query.age
  end

  def test_constrained_boolean_and_union_values
    query_class = build_query(scope_model: QueryUser) do
      prop :page, _Integer(1..), default: 1
      prop? :admin, _Boolean
      prop :mode, _Union(:fast, :full), default: :full
    end

    assert_equal 3, query_class.from_params({ page: "3" }).page
    assert_equal 1, query_class.from_params({ page: "0" }).page
    assert_equal :fast, query_class.from_params({ mode: "fast" }).mode
    assert_equal :full, query_class.from_params({ mode: "other" }).mode

    { "1" => true, "On" => true, "TRUE" => true, "0" => false, "off" => false, "False" => false }.each do |raw, value|
      assert_equal value, query_class.from_params({ admin: raw }).admin
    end
    assert_nil query_class.from_params({ admin: "maybe" }).admin
    assert_equal false, query_class.from_params({ admin: false }).admin
  end

  def test_invalid_array_elements_are_dropped_individually
    query_class = build_query(scope_model: QueryUser) do
      prop? :ages, _Array(_Integer(1..))
      prop? :flags, _Array(_Boolean)
    end

    assert_equal [1, 3], query_class.from_params({ ages: ["1", "x", "0", "3", "", nil] }).ages
    assert_equal [true, false], query_class.from_params({ flags: %w[on maybe 0] }).flags
  end

  def test_hook_returning_nil_for_present_input_is_dropped
    query_class = build_query(scope_model: QueryUser) do
      prop :code, String, default: "none", coerce: ->(raw) { (raw == "valid") ? raw : nil }
    end

    assert_equal "none", query_class.from_params({ code: "invalid" }).code
    assert_equal "valid", query_class.from_params({ code: "valid" }).code
  end

  def test_blank_string_still_clears_an_optional_default
    query_class = build_query(scope_model: QueryUser) do
      prop? :status, String, default: "active"
      prop? :age, Integer, default: 30
    end

    query = query_class.from_params({ status: "", age: "" })
    assert_nil query.status
    assert_nil query.age
  end

  def test_explicit_overrides_stay_strict
    query_class = build_query(scope_model: QueryUser) { prop? :age, Integer }

    assert_raises(Literal::TypeError) { query_class.from_params({}, age: "not an integer") }
  end

  def test_missing_or_malformed_required_prop_is_invalid_input
    query_class = build_query(scope_model: QueryUser) do
      prop :age, Integer
      prop :tenant, String
      context :tenant
    end

    error = assert_raises(Dex::InvalidInput) { query_class.from_params({ age: "abc" }) }
    assert_equal "$.age", error.path
    assert_match(/requires :age/, error.message)

    context_error = assert_raises(ArgumentError) { query_class.from_params({ age: "3" }) }
    refute_kind_of Dex::InvalidInput, context_error
    Dex.with_context(tenant: "acme") { assert_equal 3, query_class.from_params({ age: "3" }).age }
  end

  # --- Whitespace ---

  def test_strips_surrounding_whitespace
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :role, String
      prop? :roles, _Array(String)
      filter :role
      sort :name
    end

    params = ActionController::Parameters.new(user_search: { role: "  admin ", roles: [" user", "  ", ""], sort: " name " })
    query = query_class.from_params(params)

    assert_equal ["admin", ["user"], "name"], [query.role, query.roles, query.sort]
  end

  def test_whitespace_only_value_clears_an_optional_default
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop :role, _Nilable(String), default: "admin"
      filter :role
    end

    params = ActionController::Parameters.new(user_search: { role: "   " })
    assert_nil query_class.from_params(params).role
  end

  def test_coerce_hook_receives_the_stripped_value
    seen = []
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :role, String, coerce: ->(value) { seen.push(value).last.upcase }
    end

    query_class.from_params(ActionController::Parameters.new(user_search: { role: " admin " }))
    assert_equal ["admin"], seen
  end

  def test_from_serialized_keeps_whitespace
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :role, String
    end

    assert_equal " admin ", query_class.from_serialized({ "role" => " admin " }).role
  end

  # --- to_params with sort_param ---

  def test_to_params_writes_name_and_direction_with_sort_param
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :role, String
      sort_param direction: :dir
      sort :name, :age, default: "-age"
    end

    assert_equal({ sort: "age", dir: "desc" }, query_class.new.to_params)
    assert_equal({ role: "user", sort: "name", dir: "asc" }, query_class.new(role: "user", sort: "name").to_params)
  end

  def test_to_params_round_trips_through_from_params_with_sort_param
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :role, String
      sort_param direction: :direction
      sort :name, :age
    end

    query = query_class.new(role: "user", sort: "-name")
    params = ActionController::Parameters.new(user_search: query.to_params)

    assert_equal query.to_params, query_class.from_params(params).to_params
    assert_equal "-name", query_class.from_params(params).sort
  end

  def test_to_params_sort_values_are_frozen_with_sort_param
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      sort_param direction: :direction
      sort :name, default: "name"
    end

    params = query_class.new.to_params
    assert params[:sort].frozen?
    assert params[:direction].frozen?
  end
end
