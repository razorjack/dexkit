# frozen_string_literal: true

require "test_helper"

class TestQueryFromSerialized < Minitest::Test
  def setup
    setup_query_database
    seed_query_users
  end

  def search_class
    define_query(:SerializedUserSearch, scope_model: QueryUser) do
      prop? :role, String
      prop? :min_age, Integer, coerce: ->(v) { Integer(v, 10) }
      filter :role
      filter(:min_age) { |scope, value| scope.where(age: value..) }
      sort :name, :age, default: "name"
    end
  end

  def test_builds_query_from_flat_hash
    result = search_class.from_serialized({ "role" => "admin" }).resolve

    assert_equal ["Alice"], result.map(&:name)
  end

  def test_symbol_keys_and_coercion
    result = search_class.from_serialized({ min_age: "30" }).resolve

    assert_equal %w[Alice Charlie], result.map(&:name).sort
  end

  def test_sort_token_applies
    result = search_class.from_serialized({ "sort" => "-age" }).resolve

    assert_equal %w[Charlie Alice Bob], result.map(&:name)
  end

  def test_no_param_key_nesting
    error = assert_raises(Dex::InvalidInput) do
      search_class.from_serialized({ "serialized_user_search" => { "role" => "admin" } })
    end

    assert_match(/unknown key "serialized_user_search"/, error.message)
  end

  def test_unknown_keys_raise
    error = assert_raises(Dex::InvalidInput) do
      search_class.from_serialized({ "rolle" => "admin" })
    end

    assert_match(/unknown key "rolle"/, error.message)
    assert_match(/Allowed keys: :role, :min_age/, error.message)
  end

  def test_duplicate_keys_raise
    assert_raises(Dex::InvalidInput) do
      search_class.from_serialized({ "role" => "admin", :role => "user" })
    end
  end

  def test_invalid_sort_raises_instead_of_falling_back
    error = assert_raises(Dex::InvalidInput) do
      search_class.from_serialized({ "sort" => "email" })
    end

    assert_match(/invalid sort/, error.message)
    assert_match(/:name, :age/, error.message)
    assert_equal "$.sort", error.path
  end

  def test_unparseable_value_raises_without_echoing
    error = assert_raises(Dex::InvalidInput) do
      search_class.from_serialized({ "min_age" => "ten" })
    end

    assert_match(/invalid value for :min_age/, error.message)
    refute_match(/ten/, error.message)
    assert_equal "$.min_age", error.path
  end

  def test_no_blank_string_leniency
    error = assert_raises(Dex::InvalidInput) do
      search_class.from_serialized({ "min_age" => "" })
    end

    assert_equal "$.min_age", error.path
  end

  def test_context_mapped_props_are_not_external_input
    query_class = define_query(:ContextSerializedSearch, scope_model: QueryUser) do
      prop? :role, String
      prop? :tenant_id, Integer
      context :tenant_id
      filter :role
    end

    error = assert_raises(Dex::InvalidInput) do
      query_class.from_serialized({ "tenant_id" => 99 })
    end

    assert_match(/unknown key "tenant_id"/, error.message)
  end

  def test_ambient_context_still_injects
    query_class = define_query(:ContextInjectSearch, scope_model: QueryUser) do
      prop? :role, String
      prop? :tenant_id, Integer
      context :tenant_id
      filter :role
    end

    Dex.with_context(tenant_id: 7) do
      query = query_class.from_serialized({ "role" => "admin" })
      assert_equal 7, query.tenant_id
    end
  end

  def test_ref_props_are_not_external_input
    query_class = define_query(:RefSerializedSearch, scope_model: QueryUser) do
      prop? :user, _Ref(QueryUser)
      prop? :role, String
      filter :role
    end

    error = assert_raises(Dex::InvalidInput) do
      query_class.from_serialized({ "user" => 1 })
    end

    assert_match(/unknown key "user"/, error.message)
  end

  def test_scope_keyword_injects_scope
    result = search_class.from_serialized({}, scope: QueryUser.where(status: "active")).resolve

    assert_equal %w[Alice Bob], result.map(&:name).sort
  end

  def test_array_props_coerce_strictly
    query_class = define_query(:AgesSerializedSearch, scope_model: QueryUser) do
      prop? :ages, _Array(Integer)
      filter(:ages) { |scope, value| scope.where(age: value) }
    end

    result = query_class.from_serialized({ "ages" => %w[25 30] }).resolve
    assert_equal %w[Alice Bob], result.map(&:name).sort

    error = assert_raises(Dex::InvalidInput) do
      query_class.from_serialized({ "ages" => ["25", "x"] })
    end
    assert_equal "$.ages[1]", error.path
  end

  def test_explicit_null_clears_optional_prop
    query = search_class.from_serialized({ "role" => nil })

    assert_nil query.role
  end

  def test_wrong_typed_values_raise_invalid_input_never_literal_type_error
    error = assert_raises(Dex::InvalidInput) do
      search_class.from_serialized({ "min_age" => [25, 30] })
    end

    assert_equal "$.min_age", error.path
    refute_match(/25/, error.message)

    # Explicit null for a required prop is the same typed failure.
    required_class = define_query(:RequiredSerializedSearch, scope_model: QueryUser) do
      prop :role, String
      filter :role
    end

    assert_raises(Dex::InvalidInput) { required_class.from_serialized({ "role" => nil }) }
  end

  def test_symbol_props_coerce_from_json_strings
    query_class = define_query(:SymbolSerializedSearch, scope_model: QueryUser) do
      prop? :status, Symbol
      filter(:status) { |scope, value| scope.where(status: value.to_s) }
    end

    query = query_class.from_serialized({ "status" => "active" })

    assert_equal :active, query.status
    assert_equal %w[Alice Bob], query.resolve.map(&:name).sort
  end
end
