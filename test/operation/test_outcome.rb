# frozen_string_literal: true

require "test_helper"

class TestOperationOutcome < Minitest::Test
  def setup
    setup_test_database
  end

  # Ok tests
  def test_ok_wraps_value
    ok = Dex::Ok.new({ id: 1, name: "Test" })
    assert ok.ok?
    refute ok.error?
    assert_equal({ id: 1, name: "Test" }, ok.value)
    assert_equal({ id: 1, name: "Test" }, ok.value!)
  end

  def test_ok_error_is_nil
    ok = Dex::Ok.new(42)
    assert_nil ok.error
    # Uniform handling works across both branches
    assert_nil ok.error&.code
  end

  def test_err_error_is_the_error
    error = Dex::Error.new(:not_found)
    err = Dex::Err.new(error)
    assert_same error, err.error
    assert_equal :not_found, err.error&.code
  end

  def test_ok_deconstruct_keys_with_hash
    ok = Dex::Ok.new({ id: 1, name: "Test" })

    case ok
    in { id: 1, name: }
      assert_equal "Test", name
    else
      flunk "Pattern matching failed"
    end
  end

  def test_ok_deconstruct_array_pattern
    ok = Dex::Ok.new({ id: 1, name: "Test" })

    case ok
    in Dex::Ok[value]
      assert_equal({ id: 1, name: "Test" }, value)
    else
      flunk "Array pattern matching failed"
    end
  end

  def test_ok_deconstruct_returns_array
    ok = Dex::Ok.new("hello")
    assert_equal ["hello"], ok.deconstruct
  end

  def test_ok_deconstruct_keys_with_struct
    result_struct = Struct.new(:id, :name, keyword_init: true)
    ok = Dex::Ok.new(result_struct.new(id: 1, name: "Test"))

    case ok
    in { id: 1, name: }
      assert_equal "Test", name
    else
      flunk "Pattern matching failed"
    end
  end

  # Err tests
  def test_err_wraps_error
    error = Dex::Error.new(:not_found, "Record not found")
    err = Dex::Err.new(error)

    refute err.ok?
    assert err.error?
    assert_nil err.value
  end

  def test_err_value_bang_raises
    error = Dex::Error.new(:not_found, "Record not found")
    err = Dex::Err.new(error)

    raised = assert_raises(Dex::Error) do
      err.value!
    end

    assert_equal error, raised
  end

  def test_err_accessors
    error = Dex::Error.new(:validation_failed, "Invalid input", details: { field: "email" })
    err = Dex::Err.new(error)

    assert_equal :validation_failed, err.code
    assert_equal "Invalid input", err.message
    assert_equal({ field: "email" }, err.details)
  end

  def test_err_deconstruct_array_pattern
    error = Dex::Error.new(:not_found, "Gone")
    err = Dex::Err.new(error)

    case err
    in Dex::Err[wrapped_error]
      assert_equal :not_found, wrapped_error.code
    else
      flunk "Array pattern matching failed"
    end
  end

  def test_err_deconstruct_returns_array
    error = Dex::Error.new(:bad, "oops")
    err = Dex::Err.new(error)
    assert_equal [error], err.deconstruct
  end

  def test_err_deconstruct_keys
    error = Dex::Error.new(:duplicate, "Already exists", details: { id: 123 })
    err = Dex::Err.new(error)

    case err
    in { code: :duplicate, message:, details: }
      assert_equal "Already exists", message
      assert_equal({ id: 123 }, details)
    else
      flunk "Pattern matching failed"
    end
  end

  # Default call returns Ok/Err
  def test_call_returns_ok_on_success
    op = operation do
      { status: "success" }
    end

    outcome = op.new.call
    assert_instance_of Dex::Ok, outcome
    assert outcome.ok?
    assert_equal({ status: "success" }, outcome.value)
  end

  def test_call_returns_err_on_error
    op = operation do
      error!(:failure, "Something went wrong")
    end

    outcome = op.new.call
    assert_instance_of Dex::Err, outcome
    assert outcome.error?
    assert_equal :failure, outcome.code
    assert_equal "Something went wrong", outcome.message
  end

  def test_call_with_hash_return
    op = operation do
      { id: 1, status: "completed" }
    end

    outcome = op.new.call
    assert outcome.ok?
    assert_equal({ id: 1, status: "completed" }, outcome.value)
  end

  def test_call_pattern_matching_success
    op = operation do
      { user_id: 42 }
    end

    outcome = op.new.call

    case outcome
    in Dex::Ok(user_id: id)
      assert_equal 42, id
    in Dex::Err
      flunk "Should not match Err"
    end
  end

  def test_call_pattern_matching_failure
    op = operation do
      error!(:unauthorized, "Access denied")
    end

    outcome = op.new.call

    case outcome
    in Dex::Ok
      flunk "Should not match Ok"
    in Dex::Err(code: :unauthorized, message:)
      assert_equal "Access denied", message
    end
  end

  def test_call_propagates_non_dex_exceptions
    op = operation { raise StandardError, "not a dex error" }
    assert_raises(StandardError) { op.new.call }
  end

  # call! returns raw / raises
  def test_call_bang_returns_raw_value_on_success
    op = operation { { status: "ok" } }
    assert_equal({ status: "ok" }, op.new.call!)
  end

  def test_call_bang_raises_on_dex_error
    op = operation { error!(:boom, "bang") }
    err = assert_raises(Dex::Error) { op.new.call! }
    assert_equal :boom, err.code
  end

  def test_match_module_provides_ok_and_err
    test_class = Class.new do
      include Dex::Match
    end

    instance = test_class.new
    assert_equal Dex::Ok, instance.class::Ok
    assert_equal Dex::Err, instance.class::Err
  end

  # Inspect tests
  def test_ok_inspect_with_source
    source = Class.new(Dex::Operation) do
      def self.name = "Order::Place"
    end
    ok = Dex::Ok.new({ id: 1 }, source: source)
    assert_match(/Dex::Ok\(Order::Place\)/, ok.inspect)
    assert_match(/id.*1/, ok.inspect)
  end

  def test_ok_inspect_without_source
    ok = Dex::Ok.new("hello")
    assert_match(/Dex::Ok/, ok.inspect)
    assert_match(/hello/, ok.inspect)
    refute_match(/declared/, ok.inspect)
  end

  def test_err_inspect_with_source_shows_declared_codes
    source = Class.new(Dex::Operation) do
      def self.name = "Order::Place"
      error :out_of_stock, :payment_failed
    end
    err = Dex::Err.new(
      Dex::Error.new(:payment_failed, "Gateway error"),
      source: source
    )
    assert_match(/Dex::Err\(Order::Place\)/, err.inspect)
    assert_match(/:payment_failed/, err.inspect)
    assert_match(/"Gateway error"/, err.inspect)
    assert_match(/declared:.*:out_of_stock/, err.inspect)
    assert_match(/declared:.*:payment_failed/, err.inspect)
  end

  def test_err_inspect_without_source
    err = Dex::Err.new(Dex::Error.new(:not_found))
    assert_match(/Dex::Err/, err.inspect)
    assert_match(/:not_found/, err.inspect)
    refute_match(/declared/, err.inspect)
  end

  def test_err_inspect_omits_message_when_same_as_code
    err = Dex::Err.new(Dex::Error.new(:not_found))
    refute_match(/"not_found"/, err.inspect)
  end

  def test_err_inspect_shows_details_when_present
    err = Dex::Err.new(
      Dex::Error.new(:payment_failed, "Declined", details: { gateway: "stripe" })
    )
    assert_match(/details:.*gateway/, err.inspect)
  end

  def test_err_inspect_omits_details_when_nil
    err = Dex::Err.new(Dex::Error.new(:not_found))
    refute_match(/details/, err.inspect)
  end

  # Dex::Error inspect tests
  def test_error_inspect_shows_code_and_message
    error = Dex::Error.new(:payment_failed, "Gateway declined")
    assert_equal '#<Dex::Error :payment_failed "Gateway declined">', error.inspect
  end

  def test_error_inspect_omits_message_when_same_as_code
    error = Dex::Error.new(:not_found)
    assert_equal "#<Dex::Error :not_found>", error.inspect
  end

  def test_error_inspect_shows_details
    error = Dex::Error.new(:invalid, "Bad input", details: { field: "email" })
    assert_match(/:invalid/, error.inspect)
    assert_match(/"Bad input"/, error.inspect)
    assert_match(/details:.*field.*email/, error.inspect)
  end

  def test_error_to_s_returns_message
    error = Dex::Error.new(:broken, "it broke")
    assert_equal "it broke", error.to_s
  end

  def test_no_matching_pattern_error_shows_declared_codes
    source = Class.new(Dex::Operation) do
      def self.name = "Order::Place"
      error :out_of_stock, :payment_failed
    end
    err = Dex::Err.new(
      Dex::Error.new(:payment_failed),
      source: source
    )

    ex = assert_raises(NoMatchingPatternError) do
      case err
      in Dex::Ok
        nil
      in Dex::Err(code: :out_of_stock)
        nil
      end
    end

    assert_match(/Order::Place/, ex.message)
    assert_match(/:payment_failed/, ex.message)
    assert_match(/declared:/, ex.message)
  end

  def test_call_tags_ok_with_source
    op = operation { { status: "done" } }
    result = op.new.call
    assert_match(/Dex::Ok/, result.inspect)
  end

  def test_call_tags_err_with_source
    op = operation(errors: [:broken]) do
      error!(:broken, "it broke")
    end
    result = op.new.call
    assert_match(/:broken/, result.inspect)
    assert_match(/declared:.*:broken/, result.inspect)
  end

  # Integration test
  def test_call_with_params
    op = operation(params: { value: Integer }) do
      if value < 0
        error!(:invalid_value, "Value must be positive")
      else
        { doubled: value * 2 }
      end
    end

    # Success case
    success = op.new(value: 5).call
    assert success.ok?
    assert_equal({ doubled: 10 }, success.value)

    # Failure case
    failure = op.new(value: -1).call
    assert failure.error?
    assert_equal :invalid_value, failure.code
  end
end
