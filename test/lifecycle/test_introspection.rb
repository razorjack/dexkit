# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleIntrospectionTest < Minitest::Test
  def setup
    setup_lifecycle_database
    define_lifecycle_model(:LcOrder, table_name: :lifecycle_items)
    define_lifecycle(:OrderLifecycle) do
      description "Order lifecycle"
      model ::LcOrder
      history :transitions

      state :draft, initial: true
      state :pending
      state :confirmed

      transition :submit, from: :draft, to: :pending
      transition :confirm, from: :pending, to: :confirmed

      guard(:submit, :no_items, "m") { false }
    end

    ::LcOrder.include(::OrderLifecycle.mixin)
  end

  def test_states
    assert_equal [:draft, :pending, :confirmed], ::OrderLifecycle.states
  end

  def test_initial_state
    assert_equal :draft, ::OrderLifecycle.initial_state
  end

  def test_model_class
    assert_equal ::LcOrder, ::OrderLifecycle.model_class
  end

  def test_state_column
    assert_equal :state, ::OrderLifecycle.state_column
  end

  def test_history_column
    assert_equal :transitions, ::OrderLifecycle.history_column
  end

  def test_contract
    contract = ::OrderLifecycle.contract
    assert_equal [:draft, :pending, :confirmed], contract.states
    assert_equal :draft, contract.initial_state
    assert_equal 2, contract.transitions.size
    assert_equal [:no_items], contract.guards[:submit]
  end

  def test_description
    assert_equal "Order lifecycle", ::OrderLifecycle.description
  end

  def test_registry_tracks_subclasses
    assert_includes Dex::Lifecycle.registry, ::OrderLifecycle
  end
end
