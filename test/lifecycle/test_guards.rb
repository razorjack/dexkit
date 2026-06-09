# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleGuardsTest < Minitest::Test
  def setup
    setup_lifecycle_database(extras: { item_count: :integer })
    define_lifecycle_model(:LcOrder, table_name: :lifecycle_items)
    define_lifecycle(:OrderLifecycle) do
      model ::LcOrder
      history :transitions

      state :draft, initial: true
      state :pending
      state :confirmed

      transition :submit, from: :draft, to: :pending
      transition :confirm, from: :pending, to: :confirmed

      guard :submit, :no_items, "Order must have at least one item" do
        record.item_count.to_i.zero?
      end

      guard :submit, :too_many, "Too many items" do
        record.item_count.to_i > 100
      end
    end

    ::LcOrder.include(::OrderLifecycle.mixin)
  end

  def test_guard_blocks_transition_with_threat
    order = ::LcOrder.create!(item_count: 0)
    err = assert_raises(Dex::Error) { order.lifecycle.submit! }
    assert_equal :no_items, err.code
    assert_match(/guard :no_items failed/, err.message)
    # state unchanged
    assert_equal "draft", order.reload.state
  end

  def test_guard_allows_transition_when_not_triggered
    order = ::LcOrder.create!(item_count: 5)
    order.lifecycle.submit!
    assert_equal "pending", order.reload.state
  end

  def test_guards_evaluated_in_declaration_order
    # :no_items fires for item_count=0; it runs first so :too_many is never checked
    order = ::LcOrder.create!(item_count: 0)
    err = assert_raises(Dex::Error) { order.lifecycle.submit! }
    assert_equal :no_items, err.code
  end

  def test_second_guard_can_fail
    order = ::LcOrder.create!(item_count: 200)
    err = assert_raises(Dex::Error) { order.lifecycle.submit! }
    assert_equal :too_many, err.code
  end

  def test_can_transition_checks_guards
    order = ::LcOrder.create!(item_count: 0)
    refute order.lifecycle.can_submit?
    order.item_count = 5
    assert order.lifecycle.can_submit?
  end

  def test_can_transition_false_when_state_invalid
    order = ::LcOrder.create!(item_count: 5, state: "pending")
    refute order.lifecycle.can_submit?
  end

  def test_available_transitions_respects_guards
    order = ::LcOrder.create!(item_count: 0)
    refute_includes order.lifecycle.available_transitions, :submit
    order.item_count = 5
    assert_includes order.lifecycle.available_transitions, :submit
  end

  def test_safe_mode_captures_guard_failure
    order = ::LcOrder.create!(item_count: 0)
    result = order.lifecycle.submit
    assert result.error?
    assert_equal :no_items, result.error.code
  end

  def test_guard_failure_backtrace_points_at_guard_block
    order = ::LcOrder.create!(item_count: 0)
    err = assert_raises(Dex::Error) { order.lifecycle.submit! }
    assert_match(/test_guards\.rb:\d+:in `guard :no_items'/, err.backtrace.first)
  end
end
