# frozen_string_literal: true

require "test_helper"

class TestKioskQuery < Minitest::Test
  # Scopes QueryUser rows to the principal's role.
  class RoleBridge
    def allowed?(_check) = true

    def scope(request)
      QueryUser.where(role: request.principal&.dig(:role))
    end
  end

  def setup
    setup_query_database
    seed_query_users
    Dex.configure { |c| c.authorize_with = RoleBridge.new }
  end

  def actor(role)
    { type: :user, id: 1, role: role }
  end

  def search_query
    @search_query ||= define_query(:KioskUserSearch, scope_model: QueryUser) do
      prop? :status, String
      filter :status
      sort :name, :age, default: "name"
    end
  end

  def search_kiosk(**overrides)
    query_class = search_query
    options = {
      as: "search_users", visible: true, params: %i[status],
      scope: :authorized, subject: QueryUser, to: :index,
      only_sorts: %i[name], limit: 2,
      serialize: ->(r) { { "name" => r.name } }
    }.merge(overrides)

    build_kiosk { query(query_class, **options) }
  end

  def test_scoped_query_returns_fixed_envelope
    result = Dex.with_actor(actor("user")) do
      search_kiosk.call("search_users", params: {})
    end

    assert_instance_of Dex::Ok, result
    assert_equal %w[records total limit offset], result.value.keys
    assert_equal [{ "name" => "Bob" }, { "name" => "Charlie" }], result.value["records"]
    assert_equal 2, result.value["total"]
    assert_equal 2, result.value["limit"]
    assert_equal 0, result.value["offset"]
  end

  def test_no_principal_fails_closed
    result = search_kiosk.call("search_users", params: {})

    assert_instance_of Dex::Ok, result
    assert_empty result.value["records"]
  end

  def test_bridge_scope_intersects_with_filters
    result = Dex.with_actor(actor("user")) do
      search_kiosk.call("search_users", params: { "status" => "inactive" })
    end

    assert_equal [{ "name" => "Charlie" }], result.value["records"]
  end

  def test_pagination_bounds_enforced
    kiosk = search_kiosk(max_offset: 100)

    over_limit = kiosk.call("search_users", params: { "limit" => 3 })
    assert_equal :invalid_params, over_limit.code
    assert_match(/limit must be between 1 and 2/, over_limit.message)

    over_offset = kiosk.call("search_users", params: { "offset" => 101 })
    assert_equal :invalid_params, over_offset.code

    paged = Dex.with_actor(actor("user")) do
      kiosk.call("search_users", params: { "offset" => 1, "limit" => 1 })
    end
    assert_equal [{ "name" => "Charlie" }], paged.value["records"]
    assert_equal 2, paged.value["total"]
  end

  def test_sort_projection_enforced
    allowed = Dex.with_actor(actor("user")) do
      search_kiosk.call("search_users", params: { "sort" => "-name" })
    end
    assert_equal [{ "name" => "Charlie" }, { "name" => "Bob" }], allowed.value["records"]

    hidden = search_kiosk.call("search_users", params: { "sort" => "age" })
    assert_equal :invalid_params, hidden.code
    assert_match(/Valid sorts: :name/, hidden.message)
  end

  def test_hidden_filter_and_duplicate_keys_rejected_value_blind
    hidden = search_kiosk.call("search_users", params: { "role" => "admin" })
    assert_equal :invalid_params, hidden.code
    assert_match(/unknown key "role"/, hidden.message)
    refute_match(/admin/, hidden.message)

    duplicate = search_kiosk.call("search_users", params: { "status" => "a", :status => "b" })
    assert_equal :invalid_params, duplicate.code
  end

  def test_total_false_skips_counting
    result = Dex.with_actor(actor("user")) do
      search_kiosk(total: false).call("search_users", params: {})
    end

    assert_nil result.value["total"]
    refute_empty result.value["records"]
  end

  def test_lambda_scope_receives_principal
    kiosk = search_kiosk(scope: ->(principal) { QueryUser.where(role: principal&.dig(:role)) })

    result = Dex.with_actor(actor("admin")) do
      kiosk.call("search_users", params: {})
    end

    assert_equal [{ "name" => "Alice" }], result.value["records"]
  end

  def test_serializer_violations_are_dispatch_failed
    unsafe = search_kiosk(serialize: ->(r) { r })
    result = Dex.with_actor(actor("user")) do
      unsafe.call("search_users", params: {})
    end
    assert_equal :dispatch_failed, result.code

    typed = search_kiosk(
      serialize: ->(r) { { "name" => r.name } },
      returns: Dex::Operation._Hash(String, Integer)
    )
    result = Dex.with_actor(actor("user")) do
      typed.call("search_users", params: {})
    end
    assert_equal :dispatch_failed, result.code
  end

  # --- the authorized scope governs the rows returned ---

  def failed_dispatch(kiosk)
    errors = []
    subscriber = Dex::Instrumentation.subscribe(:kiosk_dispatch_failed) do |_name, payload|
      errors << payload[:error_class]
    end
    result = Dex.with_actor(actor("user")) { kiosk.call("search_users", params: {}) }
    [result, errors]
  ensure
    Dex::Instrumentation.unsubscribe(subscriber)
  end

  def test_bridge_scope_returning_nil_is_dispatch_failed
    bridge = Object.new
    def bridge.allowed?(_check) = true
    def bridge.scope(_request) = nil
    Dex.configure { |c| c.authorize_with = bridge }

    result, errors = failed_dispatch(search_kiosk)

    assert_equal :dispatch_failed, result.code
    assert_equal ["Dex::Authorize::EvaluationError"], errors
  end

  def test_lambda_scope_returning_nil_or_false_is_dispatch_failed
    [nil, false].each do |value|
      result, errors = failed_dispatch(search_kiosk(scope: -> { value }))

      assert_equal :dispatch_failed, result.code
      assert_equal ["Dex::Authorize::EvaluationError"], errors
    end
  end

  def test_scope_result_error_names_the_provider
    error = assert_raises(Dex::Authorize::EvaluationError) do
      Dex::Authorize.validate_scope!(nil, provider: "\"search_users\" scope: lambda")
    end

    assert_match(/"search_users" scope: lambda must return a queryable scope/, error.message)
    assert_match(/got NilClass/, error.message)
    assert_match(/Model\.none/, error.message)
  end

  def test_empty_scope_is_a_valid_answer
    result = Dex.with_actor(actor("user")) do
      search_kiosk(scope: -> { QueryUser.none }).call("search_users", params: {})
    end

    assert_instance_of Dex::Ok, result
    assert_empty result.value["records"]
    assert_equal 0, result.value["total"]
  end

  def test_scope_for_another_model_is_dispatch_failed
    other_model = Class.new(ActiveRecord::Base) { self.table_name = "query_users" }
    result, errors = failed_dispatch(search_kiosk(scope: -> { other_model.all }))

    assert_equal :dispatch_failed, result.code
    assert_equal ["ArgumentError"], errors
  end

  def test_filter_and_sort_blocks_cannot_leave_the_authorized_scope
    query_class = define_query(:KioskLeakySearch, scope_model: QueryUser) do
      prop? :status, String
      filter(:status) { |_scope, value| QueryUser.where(status: value) }
      sort(:recent) { |_scope| QueryUser.order(name: :desc) }
    end
    leaky = build_kiosk do
      query(query_class, as: "search_users", visible: true, params: %i[status],
        scope: :authorized, subject: QueryUser, to: :index,
        serialize: ->(r) { { "name" => r.name } })
    end

    Dex.with_actor(actor("user")) do
      filtered = leaky.call("search_users", params: { "status" => "active" })
      assert_equal [{ "name" => "Bob" }], filtered.value["records"]
      assert_equal 1, filtered.value["total"]

      sorted = leaky.call("search_users", params: { "sort" => "recent" })
      assert_equal [{ "name" => "Charlie" }, { "name" => "Bob" }], sorted.value["records"]
      assert_equal 2, sorted.value["total"]
    end
  end

  # --- explain ---

  def explain(kiosk, params)
    Dex.with_actor(actor("user")) do
      kiosk.call("explain", params: { "name" => "search_users", "params" => params })
    end
  end

  def explained_kiosk(**overrides)
    build_kiosk(parent: search_kiosk(**overrides)) { explain true }
  end

  def test_explain_reports_a_query_as_executable_when_dispatch_would_run_it
    result = explain(explained_kiosk, { "status" => "active", "sort" => "-name" })

    assert_equal(
      { "item" => "search_users", "kind" => "query", "executable" => true },
      result.value
    )
  end

  def test_explain_reports_invalid_query_input_as_not_executable
    kiosk = explained_kiosk

    refute explain(kiosk, { "role" => "admin" }).value["executable"]
    refute explain(kiosk, { "sort" => "age" }).value["executable"]
    refute explain(kiosk, { "limit" => 3 }).value["executable"]
    refute explain(kiosk, { "status" => 1 }).value["executable"]
  end

  def test_explain_reports_an_unavailable_scope_as_not_executable
    errors = []
    subscriber = Dex::Instrumentation.subscribe(:kiosk_dispatch_failed) do |_name, payload|
      errors << payload[:error_class]
    end

    result = explain(explained_kiosk(scope: -> {}), {})

    refute result.value["executable"]
    assert_equal ["Dex::Authorize::EvaluationError"], errors
  ensure
    Dex::Instrumentation.unsubscribe(subscriber)
  end

  def test_count_failures_are_failures_never_silent_nil
    broken = search_kiosk(scope: -> { QueryUser.where("no_such_column = 1") })

    result = Dex.with_actor(actor("user")) do
      broken.call("search_users", params: {})
    end

    assert_equal :dispatch_failed, result.code
  end

  def test_missing_required_query_param_is_invalid_params
    query_class = define_query(:KioskRequiredSearch, scope_model: QueryUser) do
      prop :status, String
      filter :status
    end
    kiosk = build_kiosk do
      query(query_class, as: "by_status", visible: true, params: %i[status], scope: :authorized,
        subject: QueryUser, to: :index, serialize: ->(r) { { "name" => r.name } })
    end

    result = Dex.with_actor(actor("user")) { kiosk.call("by_status", params: {}) }
    assert_equal :invalid_params, result.code
    assert_match(/requires :status/, result.message)
  end
end
