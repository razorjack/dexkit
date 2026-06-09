# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleExportTest < Minitest::Test
  def setup
    setup_lifecycle_database
    define_lifecycle_model(:LcOrder, table_name: :lifecycle_items)
    define_lifecycle(:OrderLifecycle) do
      description "Order lifecycle"
      model ::LcOrder
      history :transitions

      state :draft, initial: true
      state :pending

      transition :submit, from: :draft, to: :pending
      guard(:submit, :no_items, "m") { false }
    end

    ::LcOrder.include(::OrderLifecycle.mixin)
  end

  def test_to_h
    h = ::OrderLifecycle.to_h
    assert_equal "OrderLifecycle", h[:name]
    assert_equal "Order lifecycle", h[:description]
    assert_equal "LcOrder", h[:model]
    assert_equal "state", h[:state_column]
    assert_equal "transitions", h[:history_column]
    assert_equal ["draft", "pending"], h[:states]
    assert_equal "draft", h[:initial_state]

    transitions = h[:transitions]
    assert_equal 1, transitions.size
    t = transitions.first
    assert_equal "submit", t[:name]
    assert_equal ["draft"], t[:from]
    assert_equal "pending", t[:to]
    assert_equal ["no_items"], t[:guards]
  end

  def test_to_json_schema
    schema = ::OrderLifecycle.to_json_schema
    assert_equal "https://json-schema.org/draft/2020-12/schema", schema[:$schema]
    assert_equal "object", schema[:type]
    assert_equal "OrderLifecycle", schema[:title]
    assert_equal ["state"], schema[:required]
    assert_equal ["draft", "pending"], schema[:properties]["state"][:enum]
  end

  def test_to_json_schema_describes_history_entries
    schema = ::OrderLifecycle.to_json_schema
    items = schema[:properties]["transitions"][:items]
    assert_equal "array", schema[:properties]["transitions"][:type]
    assert_equal ["draft", "pending"], items[:properties][:state][:enum]
    assert_equal ["submit"], items[:properties][:via][:enum]
    assert_equal %w[state at], items[:required]
  end

  def test_to_json_schema_includes_machine_metadata_with_guards
    schema = ::OrderLifecycle.to_json_schema
    machine = schema[:lifecycle]
    assert_equal "LcOrder", machine[:model]
    assert_equal "draft", machine[:initial_state]
    transition = machine[:transitions].first
    assert_equal "submit", transition[:name]
    assert_equal ["no_items"], transition[:guards]
  end

  def test_to_json_schema_omits_history_property_without_history_column
    define_lifecycle_model(:LcBareOrder, table_name: :lifecycle_items)
    define_lifecycle(:BareLifecycle) do
      model ::LcBareOrder
      state :draft, initial: true
    end
    ::LcBareOrder.include(::BareLifecycle.mixin)

    schema = ::BareLifecycle.to_json_schema
    assert_equal ["state"], schema[:properties].keys
  end

  def test_aggregate_export
    data = Dex::Lifecycle.export(format: :hash)
    names = data.map { |d| d[:name] }
    assert_includes names, "OrderLifecycle"
  end
end
