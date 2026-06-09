# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleDeclarationTest < Minitest::Test
  def setup
    setup_lifecycle_database
    define_lifecycle_model(:LcOrder, table_name: :lifecycle_items)
  end

  # state

  def test_state_declaration
    lc = define_lifecycle(:OrderLifecycle) do
      model ::LcOrder
      state :draft, initial: true
      state :pending
    end

    assert_equal [:draft, :pending], lc.states
    assert_equal :draft, lc.initial_state
  end

  def test_state_name_must_be_symbol
    assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        state "draft", initial: true
      end
    end
  end

  def test_state_duplicate_raises
    assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        state :draft, initial: true
        state :draft
      end
    end
  end

  def test_state_unknown_option_raises
    err = assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        state :draft, initial: true, bogus: 1
      end
    end
    assert_match(/unknown option :bogus/, err.message)
  end

  def test_multiple_initial_states_raises_on_finalize
    lc = build_lifecycle do
      model ::LcOrder
      state :draft, initial: true
      state :pending, initial: true
    end

    err = assert_raises(ArgumentError) { lc.finalize! }
    assert_match(/declares 2 initial states/, err.message)
  end

  def test_zero_initial_states_raises
    lc = build_lifecycle do
      model ::LcOrder
      state :draft
    end

    err = assert_raises(ArgumentError) { lc.finalize! }
    assert_match(/no initial state/, err.message)
  end

  # transition

  def test_transition_declaration
    lc = define_lifecycle(:OrderLifecycle2) do
      model ::LcOrder
      state :draft, initial: true
      state :pending
      transition :submit, from: :draft, to: :pending
    end

    t = lc.find_transition(:submit)
    assert_equal :submit, t.name
    assert_equal [:draft], t.from
    assert_equal :pending, t.to
  end

  def test_transition_with_array_from
    lc = define_lifecycle(:OrderLifecycle3) do
      model ::LcOrder
      state :draft, initial: true
      state :pending
      state :cancelled
      transition :cancel, from: [:draft, :pending], to: :cancelled
    end

    assert_equal [:draft, :pending], lc.find_transition(:cancel).from
  end

  def test_transition_name_must_be_symbol
    assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        state :draft, initial: true
        transition "submit", from: :draft, to: :draft
      end
    end
  end

  def test_transition_to_must_be_single_symbol
    err = assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        state :draft, initial: true
        transition :submit, from: :draft, to: [:a, :b]
      end
    end
    assert_match(/must be a single state/, err.message)
  end

  def test_transition_duplicate_name_raises
    assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        state :draft, initial: true
        state :pending
        transition :submit, from: :draft, to: :pending
        transition :submit, from: :draft, to: :pending
      end
    end
  end

  def test_transition_reserved_name_raises
    err = assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        state :draft, initial: true
        transition :history, from: :draft, to: :draft
      end
    end
    assert_match(/reserved lifecycle method/, err.message)
  end

  def test_transition_object_method_name_raises
    # Object/Kernel methods (tap, then, freeze, ...) would shadow the safe
    # dispatch on `record.lifecycle.<name>`.
    err = assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        state :draft, initial: true
        transition :tap, from: :draft, to: :draft
      end
    end
    assert_match(/reserved lifecycle method/, err.message)
    assert_match(/record\.lifecycle\.tap/, err.message)
  end

  def test_transition_with_unknown_state_raises_on_finalize
    lc = build_lifecycle do
      model ::LcOrder
      state :draft, initial: true
      transition :submit, from: :nonexistent, to: :draft
    end

    err = assert_raises(ArgumentError) { lc.finalize! }
    assert_match(/:nonexistent is not a declared state/, err.message)
  end

  # guard

  def test_guard_declaration
    lc = define_lifecycle(:OrderLifecycle4) do
      model ::LcOrder
      state :draft, initial: true
      state :pending
      transition :submit, from: :draft, to: :pending
      guard :submit, :no_items, "Order must have at least one item" do
        false
      end
    end

    guards = lc.guards_for(:submit)
    assert_equal 1, guards.size
    assert_equal :no_items, guards.first.code
  end

  def test_guard_code_must_be_symbol
    assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        state :draft, initial: true
        state :pending
        transition :submit, from: :draft, to: :pending
        guard :submit, 123, "m" do
          false
        end
      end
    end
  end

  def test_guard_requires_block
    assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        state :draft, initial: true
        state :pending
        transition :submit, from: :draft, to: :pending
        guard(:submit, :no_items, "m")
      end
    end
  end

  def test_duplicate_guard_code_on_same_transition_raises
    assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        state :draft, initial: true
        state :pending
        transition :submit, from: :draft, to: :pending
        guard(:submit, :no_items, "m") { false }
        guard(:submit, :no_items, "m2") { false }
      end
    end
  end

  def test_same_guard_code_on_different_transitions_is_allowed
    lc = define_lifecycle(:OrderLifecycle5) do
      model ::LcOrder
      state :draft, initial: true
      state :pending
      transition :submit, from: :draft, to: :pending
      transition :confirm, from: :pending, to: :pending
      guard(:submit, :unauthorized, "m") { false }
      guard(:confirm, :unauthorized, "m") { false }
    end
    assert_equal 1, lc.guards_for(:submit).size
    assert_equal 1, lc.guards_for(:confirm).size
  end

  # before/after

  def test_before_callback
    lc = define_lifecycle(:OrderLifecycle6) do
      model ::LcOrder
      state :draft, initial: true
      state :pending
      transition :submit, from: :draft, to: :pending
      before(:submit) { nil }
    end

    assert_equal 1, lc.callbacks_for(:submit, :before).size
  end

  def test_before_requires_block
    assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        state :draft, initial: true
        transition :submit, from: :draft, to: :draft
        before(:submit)
      end
    end
  end

  # model

  def test_model_must_be_class
    assert_raises(ArgumentError) do
      build_lifecycle do
        model "Order"
      end
    end
  end

  def test_double_model_declaration_raises
    assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        state :draft, initial: true
        model ::LcOrder
      end
    end
  end

  def test_model_column_without_class_raises
    err = assert_raises(ArgumentError) do
      build_lifecycle do
        model column: :status
      end
    end
    assert_match(/requires the model class/, err.message)
  end

  # history

  def test_history_seed_initial_without_column_raises
    err = assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        history seed_initial: true
      end
    end
    assert_match(/requires the column name/, err.message)
  end

  def test_history_seed_initial_must_be_boolean
    err = assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        history :transitions, seed_initial: "yes"
      end
    end
    assert_match(/must be true or false/, err.message)
  end

  def test_double_history_declaration_raises
    err = assert_raises(ArgumentError) do
      build_lifecycle do
        model ::LcOrder
        history :transitions
        history :log
      end
    end
    assert_match(/already declares history :transitions/, err.message)
  end

  # finalize

  def test_finalize_requires_model
    lc = build_lifecycle do
      state :draft, initial: true
    end

    err = assert_raises(ArgumentError) { lc.finalize! }
    assert_match(/must declare `model`/, err.message)
  end
end
