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

  def test_second_lifecycle_include_raises
    define_lifecycle(:OtherLifecycle) do
      model ::LcOrder
      state :fresh, initial: true
    end

    err = assert_raises(ArgumentError) do
      ::LcOrder.include(::OtherLifecycle.mixin)
    end
    assert_match(/already has lifecycle OrderLifecycle/, err.message)
    assert_match(/exactly one lifecycle/, err.message)
  end

  def test_mixin_into_wrong_model_raises
    define_lifecycle_model(:LcInvoice, table_name: :lifecycle_items)

    err = assert_raises(ArgumentError) do
      ::LcInvoice.include(::OrderLifecycle.mixin)
    end
    assert_match(/declares `model LcOrder`/, err.message)
    assert_match(/included into LcInvoice/, err.message)
  end

  def test_mixin_into_subclass_of_declared_model_is_allowed
    subclass = Class.new(::LcOrder)
    subclass.include(::OrderLifecycle.mixin)
    assert_respond_to subclass.new, :lifecycle
  end

  def test_existing_lifecycle_method_raises
    define_lifecycle_model(:LcConflicting, table_name: :lifecycle_items) do
      def lifecycle
        :mine
      end
    end
    define_lifecycle(:ConflictingLifecycle) do
      model ::LcConflicting
      state :draft, initial: true
    end

    err = assert_raises(ArgumentError) do
      ::LcConflicting.include(::ConflictingLifecycle.mixin)
    end
    assert_match(/already defines #lifecycle/, err.message)
  end

  def test_state_attribute_default_without_db_default
    ActiveRecord::Schema.define do
      suppress_messages do
        create_table :bare_items, force: true do |t|
          t.string :state # no DB default
          t.json :transitions, default: []
        end
      end
    end
    define_lifecycle_model(:LcBareItem, table_name: :bare_items)
    define_lifecycle(:BareItemLifecycle) do
      model ::LcBareItem
      state :draft, initial: true
      state :pending
      transition :submit, from: :draft, to: :pending
    end
    ::LcBareItem.include(::BareItemLifecycle.mixin)

    item = ::LcBareItem.new
    assert_equal "draft", item.state
    assert item.valid?
  end
end
