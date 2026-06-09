# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleScopesTest < Minitest::Test
  def setup
    setup_lifecycle_database
    define_lifecycle_model(:LcOrder, table_name: :lifecycle_items)
    define_lifecycle(:OrderLifecycle) do
      model ::LcOrder
      history :transitions

      state :draft, initial: true
      state :pending
      state :confirmed
      state :cancelled

      transition :submit, from: :draft, to: :pending
      transition :confirm, from: :pending, to: :confirmed
      transition :cancel, from: [:draft, :pending], to: :cancelled
    end

    ::LcOrder.include(::OrderLifecycle.mixin)
  end

  def test_in_state_single
    ::LcOrder.create!(state: "pending")
    ::LcOrder.create!(state: "draft")
    assert_equal 1, ::LcOrder.in_state(:pending).count
    assert_equal 1, ::LcOrder.in_state("pending").count
  end

  def test_in_state_multiple
    ::LcOrder.create!(state: "pending")
    ::LcOrder.create!(state: "confirmed")
    ::LcOrder.create!(state: "draft")
    assert_equal 2, ::LcOrder.in_state(:pending, :confirmed).count
  end

  def test_not_in_state
    ::LcOrder.create!(state: "pending")
    ::LcOrder.create!(state: "cancelled")
    ::LcOrder.create!(state: "draft")
    assert_equal 2, ::LcOrder.not_in_state(:cancelled).count
  end

  def test_history_contains_by_state
    o1 = ::LcOrder.create!
    o1.lifecycle.submit!
    o2 = ::LcOrder.create!
    assert_equal 1, ::LcOrder.history_contains(state: "pending").count
    assert_equal [o1.id], ::LcOrder.history_contains(state: "pending").pluck(:id)
    _ = o2
  end

  def test_history_contains_by_via
    o1 = ::LcOrder.create!
    o1.lifecycle.submit!
    o1.lifecycle.confirm!
    o2 = ::LcOrder.create!
    assert_equal 1, ::LcOrder.history_contains(via: "submit").count
    _ = o2
  end

  def test_history_contains_chainable_with_in_state
    o1 = ::LcOrder.create!
    o1.lifecycle.submit!
    ::LcOrder.create!(state: "pending") # has no history entry
    assert_equal 1, ::LcOrder.in_state(:pending).history_contains(via: "submit").count
  end

  def test_history_contains_with_meta
    o1 = ::LcOrder.create!
    o1.lifecycle.submit!(meta: { agent_id: 7 })
    o2 = ::LcOrder.create!
    o2.lifecycle.submit!(meta: { agent_id: 9 })
    assert_equal 1, ::LcOrder.history_contains(meta: { agent_id: 7 }).count
  end

  def test_history_contains_unknown_key_raises
    err = assert_raises(ArgumentError) { ::LcOrder.history_contains(stat: "pending") }
    assert_match(/unknown key :stat/, err.message)
    assert_match(/Allowed: :state, :via, :meta/, err.message)
  end

  def test_history_contains_meta_must_be_hash
    err = assert_raises(ArgumentError) { ::LcOrder.history_contains(meta: "x") }
    assert_match(/meta must be a Hash/, err.message)
  end

  def test_history_contains_rejects_unsafe_meta_keys
    err = assert_raises(ArgumentError) { ::LcOrder.history_contains(meta: { "agent id" => 7 }) }
    assert_match(/must match/, err.message)
  end
end
