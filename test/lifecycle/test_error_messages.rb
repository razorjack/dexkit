# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleErrorMessagesTest < Minitest::Test
  def setup
    setup_lifecycle_database
    define_lifecycle_model(:LcOrder, table_name: :lifecycle_items)
    define_lifecycle(:OrderLifecycle) do
      model ::LcOrder
      history :transitions

      state :draft, initial: true
      state :pending
      state :confirmed

      transition :submit, from: :draft, to: :pending
      transition :confirm, from: :pending, to: :confirmed

      guard(:submit, :no_items, "Order must have at least one item") { true }
    end

    ::LcOrder.include(::OrderLifecycle.mixin)
  end

  def test_invalid_transition_message_lists_current_state
    order = ::LcOrder.create!(state: "pending")
    err = assert_raises(Dex::Error) { order.lifecycle.submit! }
    assert_match(/current state is "pending"/, err.message)
    assert_match(/OrderLifecycle/, err.message)
  end

  def test_invalid_transition_message_lists_required_states
    order = ::LcOrder.create!(state: "confirmed")
    err = assert_raises(Dex::Error) { order.lifecycle.submit! }
    assert_match(/requires: draft/, err.message)
  end

  def test_invalid_transition_message_lists_available_transitions
    order = ::LcOrder.create!(state: "pending")
    err = assert_raises(Dex::Error) { order.lifecycle.submit! }
    assert_match(/Available transitions from "pending": confirm/, err.message)
  end

  def test_guard_failure_names_the_guard
    order = ::LcOrder.create!
    err = assert_raises(Dex::Error) { order.lifecycle.submit! }
    assert_match(/guard :no_items failed/, err.message)
    assert_match(/Order must have at least one item/, err.message)
  end

  def test_all_lifecycle_errors_inherit_from_dex_error
    assert Dex::Lifecycle::ConcurrentTransition < Dex::Error
  end

  def test_error_to_s_equals_message
    order = ::LcOrder.create!(state: "pending")
    err = assert_raises(Dex::Error) { order.lifecycle.submit! }
    assert_equal err.message, err.to_s

    concurrent = Dex::Lifecycle::ConcurrentTransition.new("modified concurrently")
    assert_equal concurrent.message, concurrent.to_s
  end

  def test_dsl_error_message_on_invalid_state_in_transition
    lc = build_lifecycle do
      model ::LcOrder
      state :draft, initial: true
      transition :submit, from: :nonexistent, to: :draft
    end

    err = assert_raises(ArgumentError) { lc.finalize! }
    assert_match(/:nonexistent is not a declared state/, err.message)
    assert_match(/Declared states: draft/, err.message)
  end

  def test_dsl_error_message_on_multiple_initial
    lc = build_lifecycle do
      model ::LcOrder
      state :draft, initial: true
      state :pending, initial: true
    end

    err = assert_raises(ArgumentError) { lc.finalize! }
    assert_match(/declares 2 initial states: :draft, :pending/, err.message)
  end

  def test_dsl_error_message_on_reserved_name
    err = assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        state :draft, initial: true
        transition :history, from: :draft, to: :draft
      end
    end
    assert_match(/:history is a reserved lifecycle method/, err.message)
  end
end
