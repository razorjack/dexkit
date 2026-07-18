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

  def teardown
    Dex.configure { |c| c.authorize_with = nil }
    super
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

  def test_count_failures_are_failures_never_silent_nil
    broken = search_kiosk(scope: -> { QueryUser.where("no_such_column = 1") })

    result = Dex.with_actor(actor("user")) do
      broken.call("search_users", params: {})
    end

    assert_equal :dispatch_failed, result.code
  end
end
