# frozen_string_literal: true

require "test_helper"

# Stub ruby-llm for testing
unless defined?(RubyLLM::Tool)
  module RubyLLM
    class Tool; end
  end
end

original_verbose = $VERBOSE
$VERBOSE = nil
Dex::Tool.define_singleton_method(:require_ruby_llm!) {}
$VERBOSE = original_verbose

class TestTool < Minitest::Test
  class StaffBridge
    def allowed?(check)
      check.principal.is_a?(Hash) && check.principal[:role] == "staff"
    end
  end

  def setup
    setup_test_database
    Dex.configure { |c| c.authorize_with = StaffBridge.new }
  end

  def staff
    { type: :user, id: 1, role: "staff" }
  end

  def place_op
    define_operation(:ToolPlaceOp) do
      authorize false
      prop :quantity, Integer
      error :out_of_stock, "Out of stock"
      def perform = { "status" => "placed", "quantity" => quantity }
    end
  end

  def agent_kiosk
    op = place_op
    protected_op = define_operation(:ToolProtectedOp) do
      authorize to: :run
      def perform = { "ok" => true }
    end

    build_kiosk do
      description "Agent tools"
      operation(op, as: "place_order", visible: true, params: :all,
        serialize: :value, errors: { out_of_stock: "Out of stock" })
      operation(protected_op, as: "staff_action", visible: :authorized,
        params: :all, serialize: :value, errors: {})
      operation(protected_op, as: "guarded_action", visible: true,
        params: :all, serialize: :value, errors: {})
      explain true
    end
  end

  # --- Tool.for ---

  def test_for_renders_the_visible_set_for_the_current_actor
    kiosk = agent_kiosk

    anonymous_tools = Dex::Tool.for(kiosk)
    assert_equal %w[place_order guarded_action explain], anonymous_tools.map(&:name)

    staff_tools = Dex.with_actor(staff) { Dex::Tool.for(kiosk) }
    assert_equal %w[place_order staff_action guarded_action explain], staff_tools.map(&:name)

    staff_tools.each { |tool| assert_kind_of RubyLLM::Tool, tool }
  end

  def test_tool_carries_projection_derived_schema_and_description
    tool = Dex::Tool.for(agent_kiosk).find { |t| t.name == "place_order" }

    assert_equal "integer", tool.params_schema.dig("properties", "quantity", "type")
    assert_match(/out_of_stock \(Out of stock\)/, tool.description)
  end

  def test_execute_delegates_through_kiosk_call
    tool = Dex::Tool.for(agent_kiosk).find { |t| t.name == "place_order" }

    result = tool.execute(quantity: 2)
    assert_equal({ "status" => "placed", "quantity" => 2 }, result)

    error = tool.execute(quantity: 2, hack: true)
    assert_equal "invalid_params", error["error"]
  end

  def test_execute_authorizes_against_the_execution_time_principal
    # Rendered under staff — but nothing is captured at render time.
    kiosk = agent_kiosk
    tools = Dex.with_actor(staff) { Dex::Tool.for(kiosk) }

    # Invisible without identity: converges on unknown_item.
    invisible = tools.find { |t| t.name == "staff_action" }.execute
    assert_equal "unknown_item", invisible["error"]

    # Visible but protected: the gate denies at execution.
    denied = tools.find { |t| t.name == "guarded_action" }.execute
    assert_equal "not_authorized", denied["error"]

    authorized = Dex.with_actor(staff) do
      tools.find { |t| t.name == "staff_action" }.execute
    end
    assert_equal({ "ok" => true }, authorized)
  end

  def test_concurrent_execution_fails_closed_without_installed_identity
    tool = Dex.with_actor(staff) do
      Dex::Tool.for(agent_kiosk).find { |t| t.name == "guarded_action" }
    end

    # A pooled executor thread (created outside any with_actor) has no
    # identity: it must install one explicitly or fail closed.
    from_thread = Thread.new { tool.execute }.value
    assert_equal "not_authorized", from_thread["error"]

    installed = Thread.new do
      Dex.with_actor(staff) { tool.execute }
    end.value
    assert_equal({ "ok" => true }, installed)
  end

  # --- Tool.from ---

  def test_from_builds_single_item_anonymous_kiosk
    tool = Dex::Tool.from(place_op,
      visible: true, params: %i[quantity],
      serialize: ->(r) { r.slice("status") }, errors: :all)

    assert_equal "tool_place_op", tool.name
    assert_equal({ "status" => "placed" }, tool.execute(quantity: 1))
  end

  def test_from_renders_nothing_for_an_invisible_item
    op = place_op
    options = { visible: ->(p) { p&.dig(:role) == "staff" }, params: :all,
                serialize: :value, errors: {} }

    assert_nil Dex::Tool.from(op, **options)

    tool = Dex.with_actor(staff) { Dex::Tool.from(op, **options) }
    assert_kind_of RubyLLM::Tool, tool
  end

  def test_from_cannot_bypass_kiosk_validation
    error = assert_raises(ArgumentError) do
      Dex::Tool.from(place_op, params: :all, serialize: :value, errors: {})
    end
    assert_match(/requires visible:/, error.message)

    stanceless = define_operation(:ToolStancelessOp) { def perform = :done }
    error = assert_raises(ArgumentError) do
      Dex::Tool.from(stanceless, visible: true, params: :all, serialize: :value, errors: {})
    end
    assert_match(/no\s+authorization stance/m, error.message)

    unscoped_ref = define_operation(:ToolUnscopedRefOp) do
      authorize false
      prop :model, _Ref(TestModel)
      def perform = model.name
    end
    error = assert_raises(ArgumentError) do
      Dex::Tool.from(unscoped_ref, visible: true, params: :all, serialize: :value, errors: {})
    end
    assert_match(/unscoped ref/, error.message)
  end

  def test_from_anonymous_kiosk_is_unregistered
    before = Dex::Kiosk.registry.size
    Dex::Tool.from(place_op, visible: true, params: :all, serialize: :value, errors: {})

    assert_equal before, Dex::Kiosk.registry.size
  end

  def test_from_renders_query_items
    setup_query_database
    seed_query_users
    query_class = define_query(:ToolSearchQuery, scope_model: QueryUser) do
      prop? :role, String
      filter :role
    end

    tool = Dex::Tool.from(query_class,
      visible: true, params: :all, scope: -> { QueryUser.all },
      serialize: ->(r) { { "name" => r.name } })

    result = tool.execute(role: "admin")
    assert_equal [{ "name" => "Alice" }], result["records"]
  end

  def test_from_rejects_non_dex_classes
    error = assert_raises(ArgumentError) { Dex::Tool.from(String, visible: true) }
    assert_match(/Dex::Operation or Dex::Query/, error.message)
  end

  # --- removals ---

  def test_registry_wide_renderers_are_gone
    refute_respond_to Dex::Tool, :all
    refute_respond_to Dex::Tool, :from_namespace
    refute_respond_to Dex::Tool, :explain_tool
  end
end
