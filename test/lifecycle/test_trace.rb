# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleTraceTest < Minitest::Test
  def setup
    setup_lifecycle_database
    define_lifecycle_model(:LcOrder, table_name: :lifecycle_items)
    define_lifecycle(:OrderLifecycle) do
      model ::LcOrder
      history :transitions

      state :draft, initial: true
      state :pending
      transition :submit, from: :draft, to: :pending
    end

    ::LcOrder.include(::OrderLifecycle.mixin)
  end

  def test_trace_snapshot_included
    order = ::LcOrder.create!
    Dex::Trace.start(actor: { type: "user", id: "42" }) do
      order.lifecycle.submit!
    end
    entry = order.reload.lifecycle.history.last
    assert_kind_of Array, entry.trace
    actor_frame = entry.trace.find { |f| f["type"] == "actor" }
    assert actor_frame
    assert_equal "user", actor_frame["actor_type"]
  end

  def test_trace_has_string_keys_before_reload
    # An entry read back before save must look exactly like one read back
    # after a JSON round-trip.
    order = ::LcOrder.create!
    Dex::Trace.start(actor: { type: "user", id: "42" }) do
      order.lifecycle.submit!
    end
    entry = order.lifecycle.history.last
    actor_frame = entry.trace.find { |f| f["type"] == "actor" }
    assert actor_frame
    assert_equal "user", actor_frame["actor_type"]
  end

  def test_after_callback_receives_stage_time_trace
    received = nil
    define_lifecycle_model(:LcTracedOrder, table_name: :lifecycle_items)
    define_lifecycle(:TracedLifecycle) do
      model ::LcTracedOrder
      history :transitions

      state :draft, initial: true
      state :pending
      transition :submit, from: :draft, to: :pending
      after(:submit) { received = trace }
    end
    ::LcTracedOrder.include(::TracedLifecycle.mixin)

    order = ::LcTracedOrder.create!
    Dex::Trace.start(actor: { type: "user", id: "7" }) do
      order.lifecycle.stage.submit!
    end
    order.save!

    actor_frame = received.find { |f| f["type"] == "actor" }
    assert_equal "7", actor_frame["id"]
  end

  def test_trace_omitted_when_inactive
    order = ::LcOrder.create!
    order.lifecycle.submit!
    entry = order.reload.lifecycle.history.last
    assert_nil entry.trace
  end

  def test_trace_snapshot_staged_at_stage_time
    order = ::LcOrder.create!
    Dex::Trace.start(actor: { type: "user", id: "1" }) do
      order.lifecycle.stage.submit!
    end
    # Trace is captured at stage time, not flush time
    Dex::Trace.start(actor: { type: "user", id: "2" }) do
      order.save!
    end
    entry = order.reload.lifecycle.history.last
    actor_frame = entry.trace.find { |f| f["type"] == "actor" || f[:type] == :actor }
    assert_equal "1", actor_frame["id"] || actor_frame[:id]
  end
end
