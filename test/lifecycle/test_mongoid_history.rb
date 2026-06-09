# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleMongoidHistoryTest < Minitest::Test
  def setup
    setup_mongoid_lifecycle_database
    define_mongoid_lifecycle_model(:McOrder)
    define_lifecycle(:McOrderLifecycle) do
      model ::McOrder
      history :transitions

      state :draft, initial: true
      state :pending
      state :confirmed

      transition :submit, from: :draft, to: :pending
      transition :confirm, from: :pending, to: :confirmed
    end

    ::McOrder.include(::McOrderLifecycle.mixin)
    ::McOrder.delete_all
  end

  def test_history_round_trips_through_bson
    order = ::McOrder.create!
    order.lifecycle.submit!

    entry = order.reload.lifecycle.history.last
    assert_equal "pending", entry.state
    assert_equal "submit", entry.via
    assert_kind_of Time, entry.at
    assert entry.at.utc?
  end

  def test_meta_string_keys_after_round_trip
    order = ::McOrder.create!
    order.lifecycle.submit!(meta: { customer: { id: 7 }, reason: :fraud })

    meta = order.reload.lifecycle.history.last.meta
    assert_equal 7, meta["customer"]["id"]
    assert_equal "fraud", meta["reason"]
  end

  def test_trace_snapshot_round_trips
    order = ::McOrder.create!
    Dex::Trace.start(actor: { type: "user", id: "42" }) do
      order.lifecycle.submit!
    end

    trace = order.reload.lifecycle.history.last.trace
    actor_frame = trace.find { |f| f["type"] == "actor" }
    assert_equal "user", actor_frame["actor_type"]
  end

  def test_history_contains_by_state_via_and_meta
    o1 = ::McOrder.create!
    o1.lifecycle.submit!(meta: { agent_id: 7 })
    o2 = ::McOrder.create!
    o2.lifecycle.submit!(meta: { agent_id: 9 })
    ::McOrder.create!

    assert_equal 2, ::McOrder.history_contains(state: "pending").count
    assert_equal 2, ::McOrder.history_contains(via: "submit").count
    assert_equal 1, ::McOrder.history_contains(meta: { agent_id: 7 }).count
  end

  def test_seed_initial_on_create
    define_mongoid_lifecycle_model(:McSeededOrder, collection: "lifecycle_mongo_seeded")
    define_lifecycle(:McSeededLifecycle) do
      model ::McSeededOrder
      history :transitions, seed_initial: true

      state :draft, initial: true
      state :pending
      transition :submit, from: :draft, to: :pending
    end
    ::McSeededOrder.include(::McSeededLifecycle.mixin)
    ::McSeededOrder.delete_all

    order = ::McSeededOrder.create!
    entries = order.reload.lifecycle.history
    assert_equal 1, entries.size
    assert_equal "draft", entries.first.state
    assert_nil entries.first.via
  end
end
