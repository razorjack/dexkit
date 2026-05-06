# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleConcurrencyTest < Minitest::Test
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

  def test_optimistic_locking_raises_concurrent_transition
    skip "AR lock_version not set up" unless ::LcOrder.locking_enabled?

    o1 = ::LcOrder.create!
    o2 = ::LcOrder.find(o1.id)
    o1.lifecycle.submit!

    err = assert_raises(Dex::Lifecycle::ConcurrentTransition) { o2.lifecycle.submit! }
    assert_equal :concurrent_transition, err.code
  end
end
