# frozen_string_literal: true

require_relative "../test_helper"

# SQL generation for the Postgres backend, exercised against a stub
# connection -- the pg gem is not a dependency of this suite.
class LifecycleBackendPostgresTest < Minitest::Test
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
    @backend = Dex::Lifecycle::Backend::Postgres.new(FakeModel)
  end

  def test_update_all_attrs_appends_with_jsonb_concat
    attrs = @backend.update_all_attrs(:state, :pending, :transitions, { "state" => "pending" })

    assert_equal "pending", attrs[:state]
    assert_kind_of Arel::Nodes::SqlLiteral, attrs[:transitions]
    assert_equal(
      %(COALESCE(transitions, '[]'::jsonb) || '[{"state":"pending"}]'::jsonb),
      attrs[:transitions].to_s
    )
  end

  def test_update_all_attrs_without_history_column
    attrs = @backend.update_all_attrs(:state, :pending, nil, { "state" => "pending" })
    assert_equal({ state: "pending" }, attrs)
  end

  def test_history_contains_uses_jsonb_containment
    scope = FakeScope.new(FakeModel)
    @backend.history_contains_fragment(scope, :transitions, { state: "pending", via: :submit })

    sql, binding = scope.captured
    assert_equal "orders.transitions @> ?::jsonb", sql
    assert_equal '[{"state":"pending","via":"submit"}]', binding
  end

  def test_history_contains_meta_keys_stringified
    scope = FakeScope.new(FakeModel)
    @backend.history_contains_fragment(scope, :transitions, { meta: { agent_id: 7 } })

    _, binding = scope.captured
    assert_equal '[{"meta":{"agent_id":7}}]', binding
  end

  def test_quotes_are_escaped_in_entries
    attrs = @backend.update_all_attrs(:state, :pending, :transitions, { "meta" => { "note" => "o'brien" } })
    assert_includes attrs[:transitions].to_s, "o''brien"
  end
end
