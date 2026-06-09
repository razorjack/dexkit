# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleSafeModeTest < Minitest::Test
  def setup
    setup_lifecycle_database(extras: { blocked: :boolean })
    define_lifecycle_model(:LcOrder, table_name: :lifecycle_items)
    define_lifecycle(:OrderLifecycle) do
      model ::LcOrder
      history :transitions

      state :draft, initial: true
      state :pending
      state :confirmed

      transition :submit, from: :draft, to: :pending
      transition :confirm, from: :pending, to: :confirmed

      guard(:submit, :denied, "Not allowed") { record.blocked }
    end

    ::LcOrder.include(::OrderLifecycle.mixin)
  end

  def test_safe_mode_returns_ok_on_success
    order = ::LcOrder.create!
    result = order.lifecycle.submit
    assert_instance_of Dex::Ok, result
    assert_equal "pending", result.value
  end

  def test_safe_mode_returns_err_on_guard_failure
    order = ::LcOrder.create!(blocked: true)
    result = order.lifecycle.submit
    assert_instance_of Dex::Err, result
    assert_equal :denied, result.error.code
  end

  def test_safe_mode_returns_err_on_invalid_transition
    order = ::LcOrder.create!
    result = order.lifecycle.confirm
    assert_instance_of Dex::Err, result
    assert_equal :invalid_transition, result.error.code
  end

  def test_ok_deconstruct_array
    order = ::LcOrder.create!
    result = order.lifecycle.submit
    assert_equal ["pending"], result.deconstruct
  end

  def test_err_deconstruct_array
    order = ::LcOrder.create!
    result = order.lifecycle.confirm
    [result].each do |r|
      case r
      in Dex::Err[error]
        assert_equal :invalid_transition, error.code
      end
    end
  end

  def test_non_dex_exceptions_propagate
    define_lifecycle_model(:LcExOrder, table_name: :lifecycle_items)
    define_lifecycle(:ExLifecycle) do
      model ::LcExOrder
      state :draft, initial: true
      state :pending
      transition :submit, from: :draft, to: :pending
      before(:submit) { raise ArgumentError, "boom" }
    end

    ::LcExOrder.include(::ExLifecycle.mixin)

    order = ::LcExOrder.create!
    assert_raises(ArgumentError) { order.lifecycle.submit }
  end
end
