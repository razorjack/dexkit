# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleTransitionsTest < Minitest::Test
  def setup
    setup_lifecycle_database
    define_lifecycle_model(:LcOrder, table_name: :lifecycle_items)
    define_lifecycle(:OrderLifecycle) do
      model ::LcOrder
      history :transitions

      state :draft, initial: true
      state :pending
      state :confirmed
      state :cancelled

      transition :submit, from: :draft, to: :pending
      transition :confirm, from: :pending, to: :confirmed
      transition :cancel, from: [:draft, :pending, :confirmed], to: :cancelled
    end

    ::LcOrder.include(::OrderLifecycle.mixin)
  end

  def test_basic_bang_transition
    order = ::LcOrder.create!
    assert_equal "draft", order.state

    result = order.lifecycle.submit!
    assert_equal "pending", result
    assert_equal "pending", order.reload.state
  end

  def test_invalid_transition_raises
    order = ::LcOrder.create!
    err = assert_raises(Dex::Error) { order.lifecycle.confirm! }
    assert_equal :invalid_transition, err.code
    assert_match(/cannot transition/, err.message)
  end

  def test_safe_mode_returns_ok
    order = ::LcOrder.create!
    result = order.lifecycle.submit
    assert result.ok?
    assert_equal "pending", result.value
  end

  def test_safe_mode_returns_err_on_invalid
    order = ::LcOrder.create!
    result = order.lifecycle.confirm
    assert result.error?
    assert_equal :invalid_transition, result.error.code
  end

  def test_pattern_matching_on_ok
    order = ::LcOrder.create!
    match_state = nil
    case order.lifecycle.submit
    in Dex::Ok[state]
      match_state = state
    in Dex::Err[_]
      flunk "expected Ok"
    end
    assert_equal "pending", match_state
  end

  def test_pattern_matching_on_err
    order = ::LcOrder.create!
    captured = nil
    case order.lifecycle.confirm
    in Dex::Ok[_]
      flunk "expected Err"
    in Dex::Err[error]
      captured = error
    end
    assert_equal :invalid_transition, captured.code
  end

  def test_multi_from_transition
    order = ::LcOrder.create!(state: "pending")
    order.lifecycle.cancel!
    assert_equal "cancelled", order.reload.state
  end

  def test_record_state_is_always_a_string
    order = ::LcOrder.create!(state: "pending")
    assert_kind_of String, order.state
    refute_equal :pending, order.state
    assert order.lifecycle.in_state?(:pending)
  end

  def test_in_state_accepts_strings_and_symbols
    order = ::LcOrder.create!(state: "pending")
    assert order.lifecycle.in_state?(:pending)
    assert order.lifecycle.in_state?("pending")
    assert order.lifecycle.in_state?(:pending, :confirmed)
    refute order.lifecycle.in_state?(:draft, :confirmed)
  end

  def test_available_transitions
    order = ::LcOrder.create!
    assert_equal [:submit, :cancel], order.lifecycle.available_transitions
  end

  def test_can_transition
    order = ::LcOrder.create!
    assert order.lifecycle.can_submit?
    refute order.lifecycle.can_confirm?
  end

  def test_unknown_transition_raises_no_method_error
    order = ::LcOrder.create!
    assert_raises(NoMethodError) { order.lifecycle.nonexistent! }
  end

  def test_unknown_keyword_raises
    order = ::LcOrder.create!
    err = assert_raises(ArgumentError) { order.lifecycle.submit!(metta: { source: "api" }) }
    assert_match(/accepts only the meta: keyword, got :metta/, err.message)
  end

  def test_positional_argument_raises
    order = ::LcOrder.create!
    err = assert_raises(ArgumentError) { order.lifecycle.submit!("api") }
    assert_match(/no positional arguments/, err.message)
  end

  def test_non_hash_meta_raises
    order = ::LcOrder.create!
    err = assert_raises(ArgumentError) { order.lifecycle.submit!(meta: "api") }
    assert_match(/meta: must be a Hash/, err.message)
  end

  def test_can_predicate_rejects_arguments
    order = ::LcOrder.create!
    assert_raises(ArgumentError) { order.lifecycle.can_submit?(meta: {}) }
  end

  def test_default_initial_state_on_new_record
    order = ::LcOrder.new
    assert_equal "draft", order.state
  end

  def test_validation_rejects_invalid_state
    order = ::LcOrder.new(state: "not_a_state")
    refute order.valid?
    assert_match(/not a valid state/, order.errors[:state].first)
  end

  def test_valid_states_pass_validation
    order = ::LcOrder.new(state: "pending")
    assert order.valid?
  end

  def test_call_lifecycle_twice_reuses_accessor
    order = ::LcOrder.create!
    a1 = order.lifecycle
    a2 = order.lifecycle
    assert_same a1, a2
  end
end
