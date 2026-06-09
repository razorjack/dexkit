# frozen_string_literal: true

require_relative "../test_helper"

# The after-callback design hangs on ActiveRecord's after_commit semantics:
# fire on the outermost real commit, never on rollback, defer across
# savepoints. This matrix proves each scenario empirically.
class LifecycleTransactionsTest < Minitest::Test
  def setup
    setup_lifecycle_database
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

      after(:submit) { trail << :after_submit }
      after(:confirm) { trail << :after_confirm }
    end

    ::LcOrder.include(::OrderLifecycle.mixin)
  end

  def test_after_fires_without_surrounding_transaction
    order = ::LcOrder.create!
    order.lifecycle.submit!
    assert_equal [:after_submit], @trail
  end

  def test_after_does_not_fire_when_wrapping_transaction_raises
    order = ::LcOrder.create!
    @trail.clear

    assert_raises(RuntimeError) do
      ::LcOrder.transaction do
        order.lifecycle.submit!
        raise "abort everything"
      end
    end

    assert_empty @trail
    refute order.lifecycle.staged?, "staged list must be cleared on rollback"
    assert_equal "draft", order.reload.state
  end

  def test_after_does_not_fire_on_active_record_rollback
    order = ::LcOrder.create!
    @trail.clear

    ::LcOrder.transaction do
      order.lifecycle.submit!
      raise ActiveRecord::Rollback
    end

    assert_empty @trail
    refute order.lifecycle.staged?
    assert_equal "draft", order.reload.state
  end

  def test_after_fires_exactly_once_after_outer_commit
    order = ::LcOrder.create!
    @trail.clear
    inside = nil

    ::LcOrder.transaction do
      order.lifecycle.submit!
      inside = @trail.dup
    end

    assert_empty inside, "after must not fire inside the transaction"
    assert_equal [:after_submit], @trail
  end

  def test_after_does_not_fire_when_savepoint_commits_but_outer_rolls_back
    order = ::LcOrder.create!
    @trail.clear

    assert_raises(RuntimeError) do
      ::LcOrder.transaction do
        ::LcOrder.transaction(requires_new: true) do
          order.lifecycle.submit!
        end
        raise "outer rollback"
      end
    end

    assert_empty @trail
    assert_equal "draft", order.reload.state
  end

  def test_staged_and_hard_transitions_flush_in_order_on_outer_commit
    order = ::LcOrder.create!
    @trail.clear

    ::LcOrder.transaction do
      order.lifecycle.stage.submit!
      order.lifecycle.confirm!
    end

    assert_equal [:after_submit, :after_confirm], @trail
    assert_equal "confirmed", order.reload.state
  end

  def test_staged_flush_does_not_fire_when_save_rolls_back
    order = ::LcOrder.create!
    @trail.clear

    assert_raises(RuntimeError) do
      ::LcOrder.transaction do
        order.lifecycle.stage.submit!
        order.save!
        raise "abort"
      end
    end

    assert_empty @trail
    assert_equal "draft", order.reload.state
  end
end
