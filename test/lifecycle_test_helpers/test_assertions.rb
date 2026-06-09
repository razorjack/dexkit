# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleTestHelpersAssertionsTest < Minitest::Test
  include Dex::Lifecycle::TestHelpers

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

      guard(:submit, :no_items, "m") { record.state == "pending" }
    end

    ::LcOrder.include(::OrderLifecycle.mixin)
  end

  def test_assert_transition
    order = ::LcOrder.create!
    assert_transition(order, :submit)
    assert_equal "pending", order.state
  end

  def test_assert_transition_with_to
    order = ::LcOrder.create!
    assert_transition(order, :submit, to: "pending")
  end

  def test_assert_transition_fails
    order = ::LcOrder.create!
    assert_transition_fails(order, :confirm)
  end

  def test_assert_transition_fails_with_code
    order = ::LcOrder.create!
    assert_transition_fails(order, :confirm, code: :invalid_transition)
  end

  def test_assert_can_transition
    order = ::LcOrder.create!
    assert_can_transition(order, :submit)
  end

  def test_refute_can_transition
    order = ::LcOrder.create!
    refute_can_transition(order, :confirm)
  end

  def test_assert_in_state
    order = ::LcOrder.create!(state: "pending")
    assert_in_state(order, :pending)
    assert_in_state(order, :pending, :confirmed)
  end

  def test_assert_history_includes
    order = ::LcOrder.create!
    order.lifecycle.submit!
    assert_history_includes(order, state: "pending", via: "submit")
  end

  def test_assert_history_includes_unknown_key_raises
    order = ::LcOrder.create!
    order.lifecycle.submit!
    err = assert_raises(ArgumentError) { assert_history_includes(order, sate: "pending") }
    assert_match(/unknown key :sate/, err.message)
    assert_match(/Allowed: :state, :via, :meta/, err.message)
  end

  def test_assert_staged
    order = ::LcOrder.create!
    order.lifecycle.stage.submit!
    assert_staged(order)
    assert_staged(order, :submit)
  end

  def test_refute_staged
    order = ::LcOrder.create!
    refute_staged(order)
  end
end
