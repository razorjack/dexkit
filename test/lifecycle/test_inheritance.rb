# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleInheritanceTest < Minitest::Test
  def setup
    setup_lifecycle_database
    define_lifecycle_model(:LcOrder, table_name: :lifecycle_items)
  end

  def test_child_inherits_parent_states_and_transitions
    parent = define_lifecycle(:BaseLifecycle) do
      model ::LcOrder
      state :draft, initial: true
      state :active
      transition :activate, from: :draft, to: :active
    end

    child = Class.new(parent)
    _track_constant(:lifecycle, :PremiumLifecycle, child)
    child.class_eval do
      state :suspended
      transition :suspend, from: :active, to: :suspended
    end

    assert_equal [:draft, :active], parent.states
    assert_equal [:draft, :active, :suspended], child.states
    assert_equal [:activate, :suspend], child.transition_names
  end

  def test_child_cannot_redeclare_parent_state
    define_lifecycle(:BaseLifecycle2) do
      model ::LcOrder
      state :draft, initial: true
    end

    err = assert_raises(ArgumentError) do
      child = Class.new(::BaseLifecycle2)
      child.state :draft
    end
    assert_match(/re-declares state :draft/, err.message)
  end

  def test_child_cannot_redeclare_parent_transition
    define_lifecycle(:BaseLifecycle3) do
      model ::LcOrder
      state :draft, initial: true
      state :active
      transition :activate, from: :draft, to: :active
    end

    err = assert_raises(ArgumentError) do
      child = Class.new(::BaseLifecycle3)
      child.transition(:activate, from: :draft, to: :active)
    end
    assert_match(/re-declares transition :activate/, err.message)
    assert_match(/BaseLifecycle3/, err.message)
  end

  def test_guards_inherited_and_appended
    parent_trail = []
    child_trail = []
    parent = define_lifecycle(:BaseLifecycle4) do
      model ::LcOrder
      state :draft, initial: true
      state :active
      transition :activate, from: :draft, to: :active
      guard(:activate, :parent_guard, "p") {
        parent_trail << :p
        false
      }
    end

    child = Class.new(parent)
    child.guard(:activate, :child_guard, "c") {
      child_trail << :c
      false
    }

    guards = child.guards_for(:activate)
    assert_equal [:parent_guard, :child_guard], guards.map(&:code)
  end

  def test_child_cannot_reuse_parent_guard_code
    define_lifecycle(:BaseLifecycle6) do
      model ::LcOrder
      state :draft, initial: true
      state :active
      transition :activate, from: :draft, to: :active
      guard(:activate, :not_verified, "p") { false }
    end

    err = assert_raises(ArgumentError) do
      child = Class.new(::BaseLifecycle6)
      child.guard(:activate, :not_verified, "c") { false }
    end
    assert_match(/re-declares guard :not_verified/, err.message)
    assert_match(/BaseLifecycle6/, err.message)
  end

  def test_callbacks_inherited_and_appended
    parent = define_lifecycle(:BaseLifecycle5) do
      model ::LcOrder
      state :draft, initial: true
      state :active
      transition :activate, from: :draft, to: :active
      before(:activate) { :parent }
    end

    child = Class.new(parent)
    child.before(:activate) { :child }

    before_callbacks = child.callbacks_for(:activate, :before)
    assert_equal 2, before_callbacks.size
  end
end
