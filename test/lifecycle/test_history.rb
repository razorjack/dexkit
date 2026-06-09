# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleHistoryTest < Minitest::Test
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
    end

    ::LcOrder.include(::OrderLifecycle.mixin)
  end

  def test_history_starts_empty
    order = ::LcOrder.create!
    assert_empty order.lifecycle.history
  end

  def test_transition_appends_history
    order = ::LcOrder.create!
    order.lifecycle.submit!
    entries = order.reload.lifecycle.history
    assert_equal 1, entries.size
    entry = entries.first
    assert_equal "pending", entry.state
    assert_equal "submit", entry.via
    assert_kind_of Time, entry.at
  end

  def test_history_preserves_order
    order = ::LcOrder.create!
    order.lifecycle.submit!
    order.lifecycle.confirm!
    entries = order.reload.lifecycle.history
    assert_equal ["pending", "confirmed"], entries.map(&:state)
    assert_equal ["submit", "confirm"], entries.map(&:via)
  end

  def test_history_meta_stored_with_string_keys
    order = ::LcOrder.create!
    order.lifecycle.submit!(meta: { source: "api", agent_id: 7 })
    entry = order.reload.lifecycle.history.last
    assert_equal "api", entry.meta["source"]
    assert_equal 7, entry.meta["agent_id"]
  end

  def test_history_meta_string_keys_all_the_way_down
    # Nested hashes and symbol values are coerced on write, so an entry read
    # back before save matches one read back after a JSON round-trip.
    order = ::LcOrder.create!
    order.lifecycle.submit!(meta: { customer: { id: 7 }, reason: :fraud })

    in_memory = order.lifecycle.history.last.meta
    assert_equal 7, in_memory["customer"]["id"]
    assert_equal "fraud", in_memory["reason"]

    reloaded = order.reload.lifecycle.history.last.meta
    assert_equal in_memory, reloaded
  end

  def test_last_entry_for_returns_most_recent
    order = ::LcOrder.create!
    order.lifecycle.submit!
    first_pending = order.reload.lifecycle.history.last
    entry = order.reload.lifecycle.last_entry_for(:pending)
    assert_equal first_pending.at, entry.at
  end

  def test_last_entry_for_nil_when_no_entry
    order = ::LcOrder.create!
    order.lifecycle.submit!
    assert_nil order.reload.lifecycle.last_entry_for(:confirmed)
  end

  def test_history_at_is_utc
    order = ::LcOrder.create!
    order.lifecycle.submit!
    entry = order.reload.lifecycle.history.last
    assert entry.at.utc?
  end

  def test_history_at_format_is_iso8601
    order = ::LcOrder.create!
    order.lifecycle.submit!
    raw = order.reload.transitions.first
    at_str = raw["at"]
    assert_match(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{6}Z\z/, at_str)
  end

  def test_seed_initial_appends_entry_on_create
    define_lifecycle_model(:LcSeededOrder, table_name: :lifecycle_items)
    define_lifecycle(:SeededLifecycle) do
      model ::LcSeededOrder
      history :transitions, seed_initial: true

      state :draft, initial: true
      state :pending
      transition :submit, from: :draft, to: :pending
    end

    ::LcSeededOrder.include(::SeededLifecycle.mixin)

    order = ::LcSeededOrder.create!
    entries = order.lifecycle.history
    assert_equal 1, entries.size
    assert_equal "draft", entries.first.state
    assert_nil entries.first.via
  end

  def test_seed_initial_off_by_default
    order = ::LcOrder.create!
    assert_empty order.lifecycle.history
  end
end
