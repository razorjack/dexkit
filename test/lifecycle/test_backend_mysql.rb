# frozen_string_literal: true

require_relative "../test_helper"

# SQL generation for the MySQL backend, exercised against a stub
# connection -- the mysql2/trilogy gems are not dependencies of this suite.
class LifecycleBackendMySQLTest < Minitest::Test
  FakeConnection = Class.new do
    def quote(value)
      "'#{value.to_s.gsub("'", "''")}'"
    end
  end

  FakeModel = Class.new do
    def self.connection = FakeConnection.new
    def self.table_name = "orders"
  end

  FakeScope = Struct.new(:klass) do
    attr_reader :captured

    def where(*args)
      @captured = args
      self
    end
  end

  def setup
    @backend = Dex::Lifecycle::Backend::MySQL.new(FakeModel)
  end

  def test_update_all_attrs_appends_with_json_array_append
    attrs = @backend.update_all_attrs(:state, :pending, :transitions, { "state" => "pending" })

    assert_equal "pending", attrs[:state]
    assert_kind_of Arel::Nodes::SqlLiteral, attrs[:transitions]
    assert_equal(
      %(JSON_ARRAY_APPEND(COALESCE(transitions, JSON_ARRAY()), '$', CAST('{"state":"pending"}' AS JSON))),
      attrs[:transitions].to_s
    )
  end

  def test_update_all_attrs_without_history_column
    attrs = @backend.update_all_attrs(:state, :pending, nil, { "state" => "pending" })
    assert_equal({ state: "pending" }, attrs)
  end

  def test_history_contains_uses_json_contains
    scope = FakeScope.new(FakeModel)
    @backend.history_contains_fragment(scope, :transitions, { state: "pending" })

    sql, = scope.captured
    assert_equal %(JSON_CONTAINS(orders.transitions, '{"state":"pending"}', '$')), sql
  end

  def test_history_contains_meta_keys_stringified
    scope = FakeScope.new(FakeModel)
    @backend.history_contains_fragment(scope, :transitions, { meta: { agent_id: 7 } })

    sql, = scope.captured
    assert_includes sql, '{"meta":{"agent_id":7}}'
  end
end
