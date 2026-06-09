# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleMongoidTransitionsTest < Minitest::Test
  def setup
    setup_mongoid_lifecycle_database
    define_mongoid_lifecycle_model(:McOrder) do
      field :item_count, type: Integer, default: 0
    end
    define_lifecycle(:McOrderLifecycle) do
      model ::McOrder
      history :transitions

      state :draft, initial: true
      state :pending
      state :confirmed

      transition :submit, from: :draft, to: :pending
      transition :confirm, from: :pending, to: :confirmed

      guard :submit, :no_items, "Order must have at least one item" do
        record.item_count.to_i.zero?
      end
    end

    ::McOrder.include(::McOrderLifecycle.mixin)
    ::McOrder.delete_all
  end

  def test_bang_transition_persists
    order = ::McOrder.create!(item_count: 3)
    result = order.lifecycle.submit!
    assert_equal "pending", result
    assert_equal "pending", order.reload.state
  end

  def test_safe_mode_returns_ok_and_err
    order = ::McOrder.create!(item_count: 3)
    assert order.lifecycle.submit.ok?

    result = order.lifecycle.submit
    assert result.error?
    assert_equal :invalid_transition, result.error.code
  end

  def test_guard_blocks_transition
    order = ::McOrder.create!(item_count: 0)
    err = assert_raises(Dex::Error) { order.lifecycle.submit! }
    assert_equal :no_items, err.code
    assert_equal "draft", order.reload.state
  end

  def test_can_transition
    order = ::McOrder.create!(item_count: 3)
    assert order.lifecycle.can_submit?
    refute order.lifecycle.can_confirm?
  end

  def test_state_validation_installed
    order = ::McOrder.new(state: "bogus")
    refute order.valid?
    assert_match(/not a valid state/, order.errors[:state].first)
  end

  def test_in_state_scopes
    ::McOrder.create!(state: "pending")
    ::McOrder.create!(state: "draft")

    assert_equal 1, ::McOrder.in_state(:pending).count
    assert_equal 1, ::McOrder.not_in_state(:pending).count
  end
end
