# frozen_string_literal: true

require "test_helper"

class TestOperationError < Minitest::Test
  def setup
    setup_test_database
  end

  def test_error_raises_dex_error
    op = operation do
      error!(:invalid_input, "Name cannot be blank")
    end

    err = assert_raises(Dex::Error) do
      op.new.call!
    end

    assert_equal :invalid_input, err.code
    assert_equal "Name cannot be blank", err.message
  end

  def test_error_with_code_only
    op = operation do
      error!(:not_found)
    end

    err = assert_raises(Dex::Error) do
      op.new.call!
    end

    assert_equal :not_found, err.code
    assert_equal "not_found", err.message
  end

  def test_error_with_details
    op = operation do
      error!(:validation_failed, "Invalid data", details: { field: "email", issue: "format" })
    end

    err = assert_raises(Dex::Error) do
      op.new.call!
    end

    assert_equal :validation_failed, err.code
    assert_equal "Invalid data", err.message
    assert_equal({ field: "email", issue: "format" }, err.details)
  end

  def test_error_deconstruct_keys
    error = Dex::Error.new(:duplicate, "Record already exists", details: { id: 123 })

    case error
    in { code: :duplicate, message:, details: }
      assert_equal "Record already exists", message
      assert_equal({ id: 123 }, details)
    else
      flunk "Pattern matching failed"
    end
  end

  # Declared error messages

  def test_declared_message_used_when_error_bang_omits_it
    op = build_operation do
      error :not_found, "No such order"
      def perform = error!(:not_found)
    end

    err = assert_raises(Dex::Error) { op.new.call! }
    assert_equal "No such order", err.message
  end

  def test_explicit_error_bang_message_overrides_declared
    op = build_operation do
      error :not_found, "No such order"
      def perform = error!(:not_found, "Custom")
    end

    err = assert_raises(Dex::Error) { op.new.call! }
    assert_equal "Custom", err.message
  end

  def test_subclass_overrides_declared_message
    parent = build_operation do
      error :not_found, "Parent message"
      def perform = error!(:not_found)
    end
    child = build_operation(parent: parent) do
      error :not_found, "Child message"
    end

    err = assert_raises(Dex::Error) { child.new.call! }
    assert_equal "Child message", err.message
  end

  def test_error_with_message_and_multiple_codes_raises
    error = assert_raises(ArgumentError) do
      build_operation { error(:a, :b, "message") }
    end
    assert_match(/one code at a time/, error.message)
  end

  def test_guard_message_reachable_via_error_bang
    op = build_operation do
      guard(:suspended, "Account is suspended") { false } # passes so perform runs
      def perform = error!(:suspended)
    end

    err = assert_raises(Dex::Error) { op.new.call! }
    assert_equal "Account is suspended", err.message
  end

  # --- message isolation ---

  def test_error_result_message_cannot_rewrite_later_errors
    op = build_operation do
      error :taken, "Already taken"
      def perform = error!(:taken)
    end

    message = op.call.message
    assert_raises(FrozenError) { message << "!" }
    assert_equal "Already taken", op.call.message
  end

  def test_guard_and_rescue_messages_are_frozen_copies
    guard_text = +"Closed"
    rescue_text = +"Unavailable"
    op = build_operation do
      prop :fail, _Boolean, default: false
      guard(:closed, guard_text) { fail }
      rescue_from RuntimeError, as: :unavailable, message: rescue_text
      def perform = raise("boom")
    end

    guard_text << "!"
    rescue_text << "!"
    assert_equal "Closed", op.call(fail: true).message
    assert_equal "Unavailable", op.call.message
    refute guard_text.frozen?
    refute rescue_text.frozen?
  end

  # --- message precedence ---

  def catalog_message(op, code)
    op.contract.error_definitions.find { |d| d[:code] == code }[:message]
  end

  def test_declared_message_wins_over_guard_message_in_either_order
    declared_first = build_operation do
      error :bad, "declared"
      guard(:bad, "guard") { false }
      def perform = error!(:bad)
    end
    guard_first = build_operation do
      guard(:bad, "guard") { false }
      error :bad, "declared"
      def perform = error!(:bad)
    end

    [declared_first, guard_first].each do |op|
      assert_equal "declared", op.call.message
      assert_equal "declared", catalog_message(op, :bad)
      assert_equal [:bad], op.contract.errors
    end
  end

  def test_guard_message_is_the_default_without_a_declared_message
    op = build_operation do
      guard(:bad, "guard") { false }
      def perform = error!(:bad)
    end

    assert_equal "guard", op.call.message
    assert_equal "guard", catalog_message(op, :bad)
  end

  def test_call_site_message_wins
    op = build_operation do
      error :bad, "declared"
      def perform = error!(:bad, "call site")
    end

    assert_equal "call site", op.call.message
  end

  def test_failing_guard_uses_own_message_then_declared_then_code
    own = build_operation do
      error :bad, "declared"
      guard(:bad, "guard") { true }
    end
    declared = build_operation do
      error :bad, "declared"
      guard(:bad) { true }
    end
    bare = build_operation { guard(:bad) { true } }

    { own => "guard", declared => "declared", bare => "bad" }.each do |op, expected|
      assert_equal expected, op.call.message
      assert_equal expected, op.callable.message
      assert_equal expected, op.explain[:guards][:results].first[:message]
    end
  end

  def test_redeclared_guard_without_message_does_not_revive_parent_message
    parent = build_operation do
      prop :blocked, _Boolean, default: false
      guard(:bad, "parent guard") { blocked }
      def perform = error!(:bad)
    end
    child = Class.new(parent) { guard(:bad) { blocked } }

    assert_equal "parent guard", parent.call.message
    assert_equal "bad", child.call.message
    assert_equal "bad", child.call(blocked: true).message
    assert_nil catalog_message(child, :bad)
    refute child.contract.error_definitions.first[:ambiguous]
  end

  def test_child_declaration_overrides_parent_guard_message
    parent = build_operation do
      guard(:bad, "parent guard") { false }
      def perform = error!(:bad)
    end
    child = Class.new(parent) { error :bad, "child declared" }

    assert_equal "child declared", child.call.message
    assert_equal "child declared", catalog_message(child, :bad)
  end

  def test_rescue_message_applies_only_to_converted_exceptions
    op = build_operation do
      prop :manual, _Boolean, default: false
      error :unavailable
      rescue_from IOError, as: :unavailable, message: "try later"
      rescue_from KeyError, as: :unavailable
      prop :raise_key, _Boolean, default: false
      def perform
        error!(:unavailable) if manual
        raise(KeyError, "no key") if raise_key
        raise IOError
      end
    end

    assert_equal "unavailable", op.call(manual: true).message
    assert_equal "try later", op.call.message
    assert_equal "no key", op.call(raise_key: true).message
    assert_equal [:unavailable], op.contract.errors
  end

  def test_rescue_only_code_is_not_declared
    op = build_operation do
      error :other
      rescue_from IOError, as: :unavailable, message: "try later"
    end

    assert_equal [:other], op.contract.errors
    assert_equal "try later", catalog_message(op, :unavailable)
  end

  # --- Dex::Error escaping from perform ---

  def nested_sold_out
    build_operation do
      error :sold_out
      def perform = error!(:sold_out, "Sold out")
    end
  end

  def test_nested_error_with_a_declared_code_propagates
    inner = nested_sold_out
    outer = build_operation do
      error :sold_out
      define_method(:perform) { inner.call! }
    end

    result = outer.call
    assert_equal [:sold_out, "Sold out"], [result.code, result.message]
  end

  def test_nested_error_with_an_undeclared_code_raises
    inner = nested_sold_out
    outer = define_operation(:TestOuterCheckout) do
      error :payment_declined
      define_method(:perform) { inner.call! }
    end

    error = assert_raises(ArgumentError) { outer.call }
    assert_match(/TestOuterCheckout let Dex::Error :sold_out escape from perform/, error.message)
    assert_match(/declares only \[:payment_declined\]/, error.message)
    assert_match(/Declare it with `error :sold_out`/, error.message)
    assert_instance_of Dex::Error, error.cause
    assert_raises(ArgumentError) { outer.call! }
  end

  def test_raised_dex_error_with_an_undeclared_code_raises
    outer = build_operation do
      error :payment_declined
      def perform = raise Dex::Error.new(:sold_out)
    end

    assert_raises(ArgumentError) { outer.call }
  end

  def test_nested_error_passes_through_without_declarations
    inner = nested_sold_out
    outer = build_operation { define_method(:perform) { inner.call! } }

    assert_equal :sold_out, outer.call.code
  end

  def test_rescue_from_code_counts_as_declared
    outer = build_operation do
      error :payment_declined
      rescue_from IOError, as: :unavailable
      def perform = raise IOError, "down"
    end

    assert_equal :unavailable, outer.call.code
  end

  def test_guard_code_counts_as_declared
    inner = build_operation do
      error :closed
      def perform = error!(:closed)
    end
    outer = build_operation do
      guard(:closed) { false }
      define_method(:perform) { inner.call! }
    end

    assert_equal :closed, outer.call.code
  end

  def test_rescued_nested_error_can_be_translated
    inner = nested_sold_out
    outer = build_operation do
      error :unavailable
      define_method(:perform) do
        inner.call!
      rescue Dex::Error
        error!(:unavailable)
      end
    end

    assert_equal :unavailable, outer.call.code
  end
end
