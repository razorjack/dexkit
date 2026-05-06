# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleMixinTest < Minitest::Test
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

  def test_lifecycle_method_available_on_instance
    order = ::LcOrder.create!
    assert_respond_to order, :lifecycle
  end

  def test_lifecycle_is_accessor
    order = ::LcOrder.create!
    assert_instance_of Dex::Lifecycle::Accessor, order.lifecycle
  end

  def test_scope_in_state_installed
    assert_respond_to ::LcOrder, :in_state
    assert_respond_to ::LcOrder, :not_in_state
    assert_respond_to ::LcOrder, :history_contains
  end

  def test_reload_resets_accessor
    order = ::LcOrder.create!
    order.lifecycle.stage.submit!
    assert order.lifecycle.staged?
    order.reload
    refute order.lifecycle.staged?
  end

  def test_mixin_is_idempotent
    # Including the mixin again should not raise
    ::LcOrder.include(::OrderLifecycle.mixin)
    order = ::LcOrder.create!
    assert_respond_to order, :lifecycle
  end

  def test_dex_lifecycle_class_accessor
    assert_equal ::OrderLifecycle, ::LcOrder.dex_lifecycle_class
  end
end
