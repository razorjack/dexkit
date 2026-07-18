# frozen_string_literal: true

require "test_helper"

class TestWire < Minitest::Test
  def teardown
    Dex::Trace.clear!
    super
  end

  # --- execute ---

  def test_execute_captures_ok_result
    hash = Dex::Wire.execute(operation: "Orders::Place", service: "orders") do
      Dex::Ok.new("ord_123")
    end

    assert_equal "ok", hash[:status]
    assert_equal "ord_123", hash[:value]
  end

  def test_execute_captures_err_result
    hash = Dex::Wire.execute(operation: "Orders::Place", service: "orders") do
      Dex::Err.new(Dex::Error.new(:out_of_stock, "Not enough", details: { sku: "X" }))
    end

    assert_equal "error", hash[:status]
    assert_equal "out_of_stock", hash[:code]
    assert_equal "Not enough", hash[:message]
    assert_equal({ "sku" => "X" }, hash[:details])
  end

  def test_execute_captures_uncaught_exception_as_failed
    hash = Dex::Wire.execute(operation: "Orders::Place", service: "orders") do
      raise ArgumentError, "bad input"
    end

    assert_equal "failed", hash[:status]
    assert_equal "orders", hash[:service]
    assert_equal "Orders::Place", hash[:operation]
    assert_equal "ArgumentError", hash[:exception_class]
    assert_equal "bad input", hash[:exception_message]
  end

  def test_execute_propagates_trace_id_on_failure
    Dex::Trace.start(trace_id: "tr_testwire") do
      hash = Dex::Wire.execute(operation: "X", service: "s") { raise "boom" }
      assert_equal "tr_testwire", hash[:trace_id]
    end
  end

  def test_execute_omits_nil_trace_id
    hash = Dex::Wire.execute(operation: "X", service: "s") { raise "boom" }
    refute hash.key?(:trace_id), "trace_id should be absent when no trace is active"
  end

  def test_execute_omits_nil_service_and_operation
    hash = Dex::Wire.execute { raise "boom" }
    refute hash.key?(:service)
    refute hash.key?(:operation)
  end

  def test_execute_propagates_encode_argument_error_instead_of_wrapping_as_failed
    err = assert_raises(ArgumentError) do
      Dex::Wire.execute(operation: "X") { 42 }
    end
    assert_match(/expects Dex::Ok or Dex::Err/, err.message)
  end

  def test_execute_does_not_treat_encode_misuse_as_remote_crash
    # A block that returns a bare value (local API misuse) should not
    # be misreported as a failed remote outcome.
    assert_raises(ArgumentError) do
      Dex::Wire.execute(operation: "X", service: "s") { "bare_value" }
    end
  end

  def test_execute_encodes_raised_dex_error_as_error_not_failed
    # call! raises Dex::Error on business failures. Wire.execute must not
    # treat that as an infrastructure crash.
    hash = Dex::Wire.execute(operation: "X") do
      raise Dex::Error.new(:out_of_stock, "No stock", details: { sku: "X" })
    end

    assert_equal "error", hash[:status]
    assert_equal "out_of_stock", hash[:code]
    assert_equal "No stock", hash[:message]
    assert_equal({ "sku" => "X" }, hash[:details])
    refute hash.key?(:exception_class), "Dex::Error must not be classified as failed"
  end

  def test_execute_falls_back_to_configuration_service_name
    Dex.configure { |c| c.service_name = "orders" }
    hash = Dex::Wire.execute(operation: "Orders::Place") { raise "boom" }
    assert_equal "orders", hash[:service]
  ensure
    Dex.configure { |c| c.service_name = nil }
  end

  def test_explicit_service_overrides_configuration_default
    Dex.configure { |c| c.service_name = "orders" }
    hash = Dex::Wire.execute(operation: "X", service: "custom") { raise "boom" }
    assert_equal "custom", hash[:service]
  ensure
    Dex.configure { |c| c.service_name = nil }
  end

  # --- encode ---

  def test_encode_raises_on_non_ok_err
    assert_raises(ArgumentError) { Dex::Wire.encode(42) }
    err = assert_raises(ArgumentError) { Dex::Wire.encode("nope") }
    assert_match(/expects Dex::Ok or Dex::Err/, err.message)
  end

  def test_encode_sanitizes_complex_ok_values
    hash = Dex::Wire.encode(Dex::Ok.new({ foo: :bar, baz: [:a, :b] }))
    assert_equal "ok", hash[:status]
    assert_equal({ "foo" => "bar", "baz" => %w[a b] }, hash[:value])
  end

  def test_encode_err_omits_nil_details
    hash = Dex::Wire.encode(Dex::Err.new(Dex::Error.new(:boom, "bang")))
    refute hash.key?(:details)
  end

  def test_encode_err_sanitizes_details_like_ok_values
    err = Dex::Error.new(:nope, "no", details: { sku: :abc, qty: 2 })
    hash = Dex::Wire.encode(Dex::Err.new(err))
    assert_equal({ "sku" => "abc", "qty" => 2 }, hash[:details])
  end

  # --- not_found ---

  def test_not_found_shape
    assert_equal({ status: "not_found", key: "k.1" }, Dex::Wire.not_found(key: "k.1"))
  end

  # --- decode ---

  def test_decode_ok
    result = Dex::Wire.decode(status: "ok", value: 42)
    assert_instance_of Dex::Ok, result
    assert_equal 42, result.value
  end

  def test_decode_error
    # Wire hashes produced by encode() carry string-keyed details; decode
    # passes them through as-is (it doesn't re-symbolize).
    result = Dex::Wire.decode(status: "error", code: "out_of_stock", message: "nope",
      details: { "a" => 1 })
    assert_instance_of Dex::Err, result
    assert_equal :out_of_stock, result.code
    assert_equal "nope", result.message
    assert_equal({ "a" => 1 }, result.details)
  end

  def test_decode_failed_raises_failed_outcome
    hash = {
      status: "failed", service: "orders", operation: "Orders::Place",
      exception_class: "RuntimeError", exception_message: "boom", trace_id: "tr_x"
    }
    err = assert_raises(Dex::Wire::FailedOutcome) { Dex::Wire.decode(hash) }
    assert_equal "orders", err.service
    assert_equal "Orders::Place", err.operation
    assert_equal "RuntimeError", err.exception_class
    assert_equal "boom", err.exception_message
    assert_equal "tr_x", err.trace_id
    assert_match(/Outcome failed in orders\/Orders::Place: RuntimeError: boom \[trace: tr_x\]/, err.message)
  end

  def test_decode_not_found_raises_not_found
    err = assert_raises(Dex::Wire::NotFound) { Dex::Wire.decode(status: "not_found", key: "k.1") }
    assert_equal "k.1", err.key
    assert_match(/not_found/, err.message)
  end

  def test_decode_malformed_raises
    err = assert_raises(Dex::Wire::MalformedResponse) { Dex::Wire.decode(something: "weird") }
    assert_match(/Unrecognized/, err.message)
  end

  def test_decode_error_missing_code_raises_malformed
    err = assert_raises(Dex::Wire::MalformedResponse) do
      Dex::Wire.decode(status: "error", message: "no")
    end
    assert_match(/error wire response missing/, err.message)
    assert_match(/"code"/, err.message)
  end

  def test_decode_error_missing_message_raises_malformed
    assert_raises(Dex::Wire::MalformedResponse) do
      Dex::Wire.decode(status: "error", code: "boom")
    end
  end

  def test_decode_failed_missing_exception_fields_raises_malformed
    err = assert_raises(Dex::Wire::MalformedResponse) do
      Dex::Wire.decode(status: "failed")
    end
    assert_match(/failed wire response missing/, err.message)
    assert_match(/"exception_class"/, err.message)
    assert_match(/"exception_message"/, err.message)
  end

  def test_decode_not_found_missing_key_raises_malformed
    assert_raises(Dex::Wire::MalformedResponse) do
      Dex::Wire.decode(status: "not_found")
    end
  end

  def test_decode_accepts_string_keys
    result = Dex::Wire.decode("status" => "ok", "value" => "x")
    assert_instance_of Dex::Ok, result
    assert_equal "x", result.value
  end

  def test_decode_accepts_symbol_keys
    result = Dex::Wire.decode(status: "ok", value: "x")
    assert_equal "x", result.value
  end

  def test_decode_failed_accepts_string_keys
    hash = {
      "status" => "failed", "service" => "s", "operation" => "o",
      "exception_class" => "E", "exception_message" => "m", "trace_id" => "tr_1"
    }
    err = assert_raises(Dex::Wire::FailedOutcome) { Dex::Wire.decode(hash) }
    assert_equal "s", err.service
    assert_equal "tr_1", err.trace_id
  end

  # --- Round-trip ---

  def test_round_trip_ok
    result = Dex::Wire.decode(Dex::Wire.execute { Dex::Ok.new("value") })
    assert_instance_of Dex::Ok, result
    assert_equal "value", result.value
  end

  def test_round_trip_err
    result = Dex::Wire.decode(
      Dex::Wire.execute { Dex::Err.new(Dex::Error.new(:nope, "msg")) }
    )
    assert_instance_of Dex::Err, result
    assert_equal :nope, result.code
    assert_equal "msg", result.message
  end

  def test_round_trip_failed
    assert_raises(Dex::Wire::FailedOutcome) do
      Dex::Wire.decode(Dex::Wire.execute { raise "boom" })
    end
  end

  # --- denied: denial is a decision, not a crash ---

  def test_execute_catches_denial_before_generic_failure_capture
    result = Dex::Wire.execute do
      raise Dex::NotAuthorized.new(
        operation: "Order::Cancel",
        action: :cancel,
        actor_descriptor: { type: "user", id: "7" },
        target_descriptor: { class: "Order", id: "42" }
      )
    end

    assert_equal "denied", result[:status]
    assert_equal "Order::Cancel", result[:operation]
    assert_equal "cancel", result[:action]
    assert_equal({ type: "user", id: "7" }, result[:actor])
    assert_equal({ class: "Order", id: "42" }, result[:target])
    refute result.key?(:exception_class)
  end

  def test_denied_payload_omits_absent_fields
    result = Dex::Wire.execute do
      raise Dex::NotAuthorized.new(operation: "Order::Cancel")
    end

    assert_equal "denied", result[:status]
    refute result.key?(:actor)
    refute result.key?(:target)
  end

  def test_decode_denied_raises_reconstructed_not_authorized
    wire = {
      "status" => "denied", "operation" => "Order::Cancel", "action" => "cancel",
      "actor" => { "type" => "user", "id" => "7" }, "target" => { "class" => "Order" }
    }

    error = assert_raises(Dex::NotAuthorized) { Dex::Wire.decode(wire) }
    assert_equal "Order::Cancel", error.operation
    assert_equal :cancel, error.action
    assert_equal({ type: "user", id: "7" }, error.actor_descriptor)
    assert_equal({ class: "Order" }, error.target_descriptor)
  end

  def test_decode_denied_without_operation_is_malformed
    assert_raises(Dex::Wire::MalformedResponse) do
      Dex::Wire.decode("status" => "denied")
    end
  end

  def test_round_trip_denied
    denial = Dex::NotAuthorized.new(operation: "Order::Cancel", action: :cancel,
      actor_descriptor: { type: "user", id: "7" })

    reconstructed = assert_raises(Dex::NotAuthorized) do
      Dex::Wire.decode(Dex::Wire.execute { raise denial })
    end

    assert_equal denial.operation, reconstructed.operation
    assert_equal denial.action, reconstructed.action
    assert_equal denial.actor_descriptor, reconstructed.actor_descriptor
  end

  # --- FailedOutcome message formatting ---

  def test_failed_outcome_message_with_unknown_location
    err = Dex::Wire::FailedOutcome.new(
      service: nil, operation: nil,
      exception_class: "E", exception_message: "m", trace_id: nil
    )
    assert_match(/Outcome failed in \(unknown\)/, err.message)
    assert_match(/\[trace: -\]/, err.message)
  end
end
