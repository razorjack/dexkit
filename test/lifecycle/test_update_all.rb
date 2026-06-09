# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleUpdateAllTest < Minitest::Test
  def setup
    setup_lifecycle_database
    define_lifecycle_model(:LcOrder, table_name: :lifecycle_items)
    define_lifecycle(:OrderLifecycle) do
      model ::LcOrder
      history :transitions

      state :draft, initial: true
      state :pending
      state :cancelled

      transition :submit, from: :draft, to: :pending
      transition :cancel, from: [:draft, :pending], to: :cancelled
    end

    ::LcOrder.include(::OrderLifecycle.mixin)
  end

  def test_update_attrs_for_returns_hash
    attrs = ::OrderLifecycle.update_attrs_for(:submit)
    assert_equal "pending", attrs[:state]
    assert_kind_of Arel::Nodes::SqlLiteral, attrs[:transitions]
  end

  def test_update_attrs_for_usable_with_update_all
    3.times { ::LcOrder.create! }

    affected = ::LcOrder.where(state: "draft").update_all(
      ::OrderLifecycle.update_attrs_for(:submit, meta: { reason: "auto" })
    )
    assert_equal 3, affected

    ::LcOrder.all.each do |o|
      assert_equal "pending", o.state
      assert_equal 1, o.lifecycle.history.size
      entry = o.lifecycle.history.last
      assert_equal "pending", entry.state
      assert_equal "submit", entry.via
      assert_equal "auto", entry.meta["reason"]
    end
  end

  def test_update_attrs_for_unknown_transition_raises
    err = assert_raises(ArgumentError) do
      ::OrderLifecycle.update_attrs_for(:nonexistent)
    end
    assert_match(/no transition/, err.message)
  end

  def test_update_attrs_for_with_to_for_ad_hoc_moves
    attrs = ::OrderLifecycle.update_attrs_for(:reset, to: :draft)
    assert_equal "draft", attrs[:state]
  end

  def test_update_attrs_for_to_must_be_declared_state
    err = assert_raises(ArgumentError) do
      ::OrderLifecycle.update_attrs_for(:reset, to: :unknown)
    end
    assert_match(/not a declared state/, err.message)
  end

  def test_update_attrs_for_to_must_be_symbol
    err = assert_raises(ArgumentError) do
      ::OrderLifecycle.update_attrs_for(:reset, to: "draft")
    end
    assert_match(/to: must be a Symbol/, err.message)
  end

  def test_update_attrs_for_declared_transition_with_to_raises
    err = assert_raises(ArgumentError) do
      ::OrderLifecycle.update_attrs_for(:submit, to: :cancelled)
    end
    assert_match(/:submit is a declared transition/, err.message)
    assert_match(/its target is :pending/, err.message)
  end

  def test_update_attrs_for_meta_must_be_hash
    err = assert_raises(ArgumentError) do
      ::OrderLifecycle.update_attrs_for(:submit, meta: "auto")
    end
    assert_match(/meta: must be a Hash/, err.message)
  end

  def test_ad_hoc_records_passed_name_as_via
    ::LcOrder.create!(state: "pending")
    ::LcOrder.where(state: "pending").update_all(
      ::OrderLifecycle.update_attrs_for(:reset, to: :draft)
    )
    entry = ::LcOrder.first.lifecycle.history.last
    assert_equal "draft", entry.state
    assert_equal "reset", entry.via
  end
end
