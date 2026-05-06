# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleCallbacksTest < Minitest::Test
  def setup
    setup_lifecycle_database(extras: { note: :string })
    define_lifecycle_model(:LcOrder, table_name: :lifecycle_items)

    @trail = []
    trail = @trail

    define_lifecycle(:OrderLifecycle) do
      model ::LcOrder
      history :transitions

      state :draft, initial: true
      state :pending
      state :confirmed

      transition :submit, from: :draft, to: :pending
      transition :confirm, from: :pending, to: :confirmed

      before(:submit) do
        trail << :before_submit
        record.note = "before_submit"
      end

      after(:submit) do
        trail << :after_submit
      end

      before(:confirm) do
        trail << :before_confirm
      end

      after(:any) do
        trail << :after_any
      end
    end

    ::LcOrder.include(::OrderLifecycle.mixin)
  end

  def test_before_callback_runs
    order = ::LcOrder.create!
    order.lifecycle.submit!
    assert_includes @trail, :before_submit
    assert_equal "before_submit", order.reload.note
  end

  def test_after_callback_runs
    order = ::LcOrder.create!
    order.lifecycle.submit!
    assert_includes @trail, :after_submit
  end

  def test_any_callback_runs_for_all_transitions
    order = ::LcOrder.create!
    order.lifecycle.submit!
    assert_equal 1, @trail.count(:after_any)
    order.lifecycle.confirm!
    assert_equal 2, @trail.count(:after_any)
  end

  def test_callback_order
    order = ::LcOrder.create!
    order.lifecycle.submit!
    # before comes before after
    before_idx = @trail.index(:before_submit)
    after_idx = @trail.index(:after_submit)
    assert before_idx < after_idx
  end

  def test_before_callback_can_modify_record
    order = ::LcOrder.create!
    order.lifecycle.submit!
    # `before` modified the record, and the save persisted it
    assert_equal "before_submit", order.reload.note
  end

  def test_raising_in_before_aborts_transition
    define_lifecycle(:RaisingLifecycle) do
      model ::LcOrder
      state :draft, initial: true
      state :pending
      transition :submit, from: :draft, to: :pending
      before(:submit) do
        raise "boom"
      end
    end

    # Install a new model to test against
    define_lifecycle_model(:LcOrder2, table_name: :lifecycle_items)
    ::LcOrder2.include(::RaisingLifecycle.mixin)

    order = ::LcOrder2.create!
    assert_raises(RuntimeError) { order.lifecycle.submit! }
    # state was written in-memory but save never happened
    order.reload
    assert_equal "draft", order.state
  end
end
