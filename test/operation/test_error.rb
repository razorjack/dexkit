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
end
