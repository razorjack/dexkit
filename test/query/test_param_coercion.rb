# frozen_string_literal: true

require "test_helper"
require "action_controller"

class TestQueryParamCoercion < Minitest::Test
  def setup
    setup_query_database
    seed_query_users
  end

  def test_custom_coerce_handles_non_iso_format
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :since, Date, coerce: ->(raw) { Date.strptime(raw, "%m/%d/%Y") }
      filter(:since) { |scope, value| scope.where("created_at >= ?", value) }
    end

    params = ActionController::Parameters.new(user_search: { since: "12/31/2020" })
    query = query_class.from_params(params)
    assert_equal Date.new(2020, 12, 31), query.since
  end

  def test_custom_coerce_returning_nil_drops_the_filter
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :since, Date, coerce: ->(raw) { Date.strptime(raw, "%m/%d/%Y") }
      filter(:since) { |scope, value| scope.where("created_at >= ?", value) }
    end

    # Built-in switch is bypassed; a raise inside the proc drops to nil
    params = ActionController::Parameters.new(user_search: { since: "not-a-date" })
    query = query_class.from_params(params)
    assert_nil query.since
  end

  def test_custom_coerce_explicit_nil_return
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :code, String, coerce: ->(raw) { (raw == "valid") ? raw : nil }
      filter :code
    end

    params = ActionController::Parameters.new(user_search: { code: "invalid" })
    assert_nil query_class.from_params(params).code
  end

  def test_props_without_coerce_keep_builtin_behavior
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :age, Integer
      filter :age, :gte
    end

    params = ActionController::Parameters.new(user_search: { age: "25" })
    assert_equal 25, query_class.from_params(params).age
  end

  def test_coerce_applies_per_element_for_array_props
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :days, _Array(Date), coerce: ->(raw) { Date.strptime(raw, "%m/%d/%Y") }
      filter(:days) { |scope, value| scope.where(created_at: value) }
    end

    params = ActionController::Parameters.new(
      user_search: { days: ["12/31/2020", "01/01/2021"] }
    )
    query = query_class.from_params(params)
    assert_equal [Date.new(2020, 12, 31), Date.new(2021, 1, 1)], query.days
  end

  def test_coerce_inherited_by_subclass
    parent = define_query(:ParentSearch, scope_model: QueryUser) do
      prop? :since, Date, coerce: ->(raw) { Date.strptime(raw, "%m/%d/%Y") }
      filter(:since) { |scope, value| scope.where("created_at >= ?", value) }
    end
    child = define_query(:ChildSearch, parent: parent, scope_model: QueryUser)

    params = ActionController::Parameters.new(child_search: { since: "12/31/2020" })
    assert_equal Date.new(2020, 12, 31), child.from_params(params).since
  end

  def test_subclass_redeclaring_prop_resets_inherited_coerce
    parent = define_query(:ParentSearch, scope_model: QueryUser) do
      prop? :value, Date, coerce: ->(raw) { Date.strptime(raw, "%m/%d/%Y") }
    end
    child = define_query(:ChildSearch, parent: parent, scope_model: QueryUser) do
      prop? :value, Integer
    end

    # The retyped prop uses the built-in Integer coercion, not the inherited
    # Date proc (which would raise on "25" and silently drop it to nil).
    params = ActionController::Parameters.new(child_search: { value: "25" })
    assert_equal 25, child.from_params(params).value
  end

  def test_subclass_redeclaring_prop_can_set_its_own_coerce
    parent = define_query(:ParentSearch, scope_model: QueryUser) do
      prop? :value, Date, coerce: ->(raw) { Date.strptime(raw, "%m/%d/%Y") }
    end
    child = define_query(:ChildSearch, parent: parent, scope_model: QueryUser) do
      prop? :value, Date, coerce: ->(raw) { Date.strptime(raw, "%Y-%m-%d") }
    end

    # The parent's "%m/%d/%Y" proc would reject this ISO input; the child's
    # own proc wins.
    params = ActionController::Parameters.new(child_search: { value: "2021-01-15" })
    assert_equal Date.new(2021, 1, 15), child.from_params(params).value
  end

  def test_coerce_not_callable_raises_at_declaration
    err = assert_raises(ArgumentError) do
      build_query(scope_model: QueryUser) do
        prop? :since, Date, coerce: "nope"
      end
    end
    assert_match(/coerce: must respond to #call/, err.message)
  end

  def test_coerce_passes_through_other_prop_options
    query_class = define_query(:UserSearch, scope_model: QueryUser) do
      prop? :role, String, default: "user", coerce: ->(raw) { raw.downcase }
      filter :role
    end

    # default still applies when the param is absent
    assert_equal "user", query_class.new.role
    # coerce still runs at the params boundary
    params = ActionController::Parameters.new(user_search: { role: "ADMIN" })
    assert_equal "admin", query_class.from_params(params).role
  end
end
