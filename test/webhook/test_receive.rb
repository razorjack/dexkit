# frozen_string_literal: true

require "test_helper"

class WebhookReceiveTest < Minitest::Test
  def define_dispatcher
    define_webhook(:StripeWebhook) do
      source :stripe
      verify { headers["Stripe-Signature"] == "valid" }
      route { payload["type"] }
      dedup false
    end
  end

  def define_charge_succeeded(&perform_block)
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      on "charge.succeeded"
      prop :charge_id, String, at: "data.object.id"
      prop :amount, Integer, at: "data.object.amount"
      discard :unknown_order, "No order references this charge"
      failure :payments_degraded
      define_method(:perform, &perform_block) if perform_block
    end
  end

  def charge_body(id: "ch_9", amount: 4999, type: "charge.succeeded")
    JSON.generate("type" => type, "data" => { "object" => { "id" => id, "amount" => amount } })
  end

  def deliver(body: charge_body, signature: "valid", owner: StripeWebhook, **options)
    owner.receive(webhook_env(body: body, headers: { "Stripe-Signature" => signature }, **options))
  end

  # --- the happy path ---

  def test_a_verified_matched_delivery_is_handled
    define_dispatcher
    seen = {}
    define_charge_succeeded { seen[:props] = [charge_id, amount] }

    receipt = deliver
    assert_equal :handled, receipt.status
    assert_equal 200, receipt.http_status
    assert_equal ChargeSucceeded, receipt.webhook_class
    assert_match(/\Awh_/, receipt.execution_id)
    assert_equal ["ch_9", 4999], seen[:props]
    assert_equal "", receipt.response_body
  end

  def test_perform_sees_payload_metadata_and_the_installed_actor
    define_dispatcher
    seen = {}
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      on "charge.succeeded"
      persist_headers "Stripe-Signature"
      define_method(:perform) do
        seen[:payload_type] = payload["type"]
        seen[:metadata] = metadata
        seen[:actor] = Dex.actor
        seen[:trace] = Dex::Trace.to_s
      end
    end

    deliver
    assert_equal "charge.succeeded", seen[:payload_type]
    assert_match(/\Awh_/, seen[:metadata].execution_id)
    assert_nil seen[:metadata].delivery_id
    assert_equal({ "Stripe-Signature" => "valid" }, seen[:metadata].headers)
    assert_in_delta Time.now.utc.to_f, seen[:metadata].received_at.to_f, 5
    assert_equal({ type: "webhook", id: "stripe" }, seen[:actor])
    assert_equal "webhook:stripe > ChargeSucceeded [webhook]", seen[:trace]
  end

  def test_receive_accepts_objects_exposing_a_rack_env
    define_dispatcher
    define_charge_succeeded {}
    request_like = Struct.new(:env).new(webhook_env(
      body: charge_body, headers: { "Stripe-Signature" => "valid" }
    ))

    assert_equal :handled, StripeWebhook.receive(request_like).status
  end

  # --- verification: the airlock ---

  def test_a_wrong_signature_is_rejected_with_401_and_nothing_else_runs
    define_dispatcher
    ran = false
    define_charge_succeeded { ran = true }

    receipt = deliver(signature: "forged")
    assert_equal :rejected, receipt.status
    assert_equal 401, receipt.http_status
    refute ran
  end

  def test_verify_false_opts_out_of_verification
    define_webhook(:InternalHook) do
      source :internal
      verify false
      dedup false
      def perform = nil
    end

    receipt = InternalHook.receive(webhook_env(body: "{}"))
    assert_equal :handled, receipt.status
  end

  def test_a_non_boolean_verifier_result_is_a_failure_not_a_rejection
    define_webhook(:SloppyHook) do
      source :sloppy
      verify { nil }
      dedup false
      def perform = nil
    end

    receipt = SloppyHook.receive(webhook_env(body: "{}"))
    assert_equal :failed, receipt.status
    assert_equal 500, receipt.http_status
    assert_match(/verify returned nil/, receipt.exception.message)
    assert_match(/strictly boolean/, receipt.exception.message)
  end

  def test_a_raising_verifier_is_a_failure_not_a_rejection
    define_webhook(:OutageHook) do
      source :outage
      verify { raise "secrets manager down" }
      dedup false
      def perform = nil
    end

    receipt = OutageHook.receive(webhook_env(body: "{}"))
    assert_equal :failed, receipt.status
    assert_equal "secrets manager down", receipt.exception.message
  end

  def test_a_verify_block_touching_an_unparseable_payload_is_malformed
    define_webhook(:PayloadPeeker) do
      source :peeker
      verify { payload["token"] == "x" }
      dedup false
      def perform = nil
    end

    receipt = PayloadPeeker.receive(webhook_env(body: "{nope"))
    assert_equal :malformed, receipt.status
    assert_equal 422, receipt.http_status
  end

  def test_verify_accepts_a_callable_object
    verifier = ->(request) { request.headers["X-Token"] == "tok" }
    define_webhook(:CallableHook) do
      source :callable
      verify verifier
      dedup false
      def perform = nil
    end

    assert_equal :handled,
      CallableHook.receive(webhook_env(body: "{}", headers: { "X-Token" => "tok" })).status
    assert_equal :rejected,
      CallableHook.receive(webhook_env(body: "{}")).status
  end

  # --- boundary classification ---

  def test_oversized_bodies_answer_413_before_verification
    define_dispatcher
    verify_ran = false
    StripeWebhook.verify { verify_ran = true }
    Dex.configure { |c| c.webhook_max_body_size = 32 }

    receipt = deliver(body: "x" * 64)
    assert_equal :oversized, receipt.status
    assert_equal 413, receipt.http_status
    refute verify_ran
  ensure
    Dex.configure { |c| c.webhook_max_body_size = 1_048_576 }
  end

  def test_an_unparseable_body_is_malformed
    define_dispatcher
    receipt = deliver(body: "{nope")
    assert_equal :malformed, receipt.status
  end

  def test_a_nil_route_discriminator_is_malformed_not_unmatched
    define_dispatcher
    receipt = deliver(body: JSON.generate("data" => {}))
    assert_equal :malformed, receipt.status
  end

  def test_a_prop_type_mismatch_is_malformed
    define_dispatcher
    define_charge_succeeded {}
    receipt = deliver(body: charge_body(amount: "a lot"))
    assert_equal :malformed, receipt.status
    assert_equal 422, receipt.http_status
  end

  # --- unmatched events ---

  def test_unmatched_events_are_acked_and_ignored_by_default
    define_dispatcher
    define_charge_succeeded {}
    receipt = deliver(body: charge_body(type: "invoice.created"))
    assert_equal :unmatched, receipt.status
    assert_equal 200, receipt.http_status
  end

  def test_unmatched_error_renders_422
    define_dispatcher
    StripeWebhook.unmatched :error
    define_charge_succeeded {}
    receipt = deliver(body: charge_body(type: "invoice.created"))
    assert_equal :unmatched, receipt.status
    assert_equal 422, receipt.http_status
  end

  # --- dispositions ---

  def test_discard_is_terminal_and_acked
    define_dispatcher
    define_charge_succeeded { discard!(:unknown_order) }

    receipt = deliver
    assert_equal :discarded, receipt.status
    assert_equal :unknown_order, receipt.code
    assert_equal 200, receipt.http_status
    assert_nil receipt.exception
  end

  def test_error_is_a_declared_retryable_failure
    define_dispatcher
    define_charge_succeeded { fail!(:payments_degraded) }

    receipt = deliver
    assert_equal :failed, receipt.status
    assert_equal :payments_degraded, receipt.code
    assert_equal 500, receipt.http_status
    assert_nil receipt.exception
  end

  def test_undeclared_disposition_codes_fail_loudly
    define_dispatcher
    define_charge_succeeded { discard!(:not_declared) }

    receipt = deliver
    assert_equal :failed, receipt.status
    assert_match(/undeclared code :not_declared/, receipt.exception.message)
    assert_match(/Declared discard codes: \[:unknown_order\]/, receipt.exception.message)
  end

  def test_an_unexpected_exception_is_a_failure
    define_dispatcher
    define_charge_succeeded { raise "kaboom" }

    receipt = deliver
    assert_equal :failed, receipt.status
    assert_equal 500, receipt.http_status
    assert_equal "kaboom", receipt.exception.message
  end

  # --- NotImplementedError (a ScriptError) is captured, never escaped ---

  def test_a_concrete_webhook_without_perform_is_a_captured_failure
    define_dispatcher
    # No define_method(:perform): the default raises NotImplementedError.
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) { on "charge.succeeded" }

    failed = []
    sub = Dex::Instrumentation.subscribe(:webhook_failed) { |_e, p| failed << p }
    receipt = deliver
    assert_equal :failed, receipt.status
    assert_equal 500, receipt.http_status
    assert_kind_of NotImplementedError, receipt.exception
    assert_equal 1, failed.size
  ensure
    Dex::Instrumentation.unsubscribe(sub)
  end

  def test_a_verify_block_raising_not_implemented_error_is_a_failure_not_a_raise
    define_webhook(:TodoHook) do
      source :todo
      dedup false
      verify { raise NotImplementedError, "wire your verifier" }
      def perform = nil
    end

    receipt = TodoHook.receive(webhook_env(body: "{}"))
    assert_equal :failed, receipt.status
    assert_kind_of NotImplementedError, receipt.exception
  end

  def test_an_escaped_dex_error_from_nested_code_is_an_unexpected_failure
    define_dispatcher
    define_charge_succeeded { raise Dex::Error.new(:payments_degraded, "from a nested call!") }

    receipt = deliver
    assert_equal :failed, receipt.status
    assert_nil receipt.code
    assert_kind_of Dex::Error, receipt.exception
  end

  def test_a_returned_dex_err_is_rejected_prescriptively
    define_dispatcher
    failing_op = build_operation do
      def perform = error!(:nope)
    end
    define_charge_succeeded { failing_op.call }

    receipt = deliver
    assert_equal :failed, receipt.status
    assert_match(/returned a Dex::Err \(code :nope\)/, receipt.exception.message)
    assert_match(/Use call! so failures propagate/, receipt.exception.message)
  end

  def test_not_authorized_from_downstream_is_terminal_and_acknowledged
    define_dispatcher
    define_charge_succeeded do
      raise Dex::NotAuthorized.new(operation: "Order::MarkPaid")
    end

    receipt = deliver
    assert_equal :unauthorized, receipt.status
    assert_equal 200, receipt.http_status
    assert_nil receipt.exception
  end

  def test_rescue_from_feeds_the_disposition_channel_as_a_declared_error
    define_dispatcher
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      on "charge.succeeded"
      rescue_from Timeout::Error, as: :payments_degraded
      def perform = raise(Timeout::Error, "upstream slow")
    end

    receipt = deliver
    assert_equal :failed, receipt.status
    assert_equal :payments_degraded, receipt.code
    assert_nil receipt.exception
  end

  def test_rescue_from_codes_count_as_declared_for_error_bang
    define_dispatcher
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      on "charge.succeeded"
      rescue_from Timeout::Error, as: :upstream_timeout
      def perform = fail!(:upstream_timeout)
    end

    assert_includes ChargeSucceeded._webhook_failure_codes, :upstream_timeout

    receipt = deliver
    assert_equal :failed, receipt.status
    assert_equal :upstream_timeout, receipt.code
    assert_nil receipt.exception
  end

  def test_receive_bang_propagates_captured_exceptions
    define_dispatcher
    define_charge_succeeded { raise "kaboom" }

    error = assert_raises(RuntimeError) do
      StripeWebhook.receive!(webhook_env(body: charge_body, headers: { "Stripe-Signature" => "valid" }))
    end
    assert_equal "kaboom", error.message
  end

  def test_receive_bang_returns_the_receipt_when_no_exception_was_captured
    define_dispatcher
    define_charge_succeeded { fail!(:payments_degraded) }

    receipt = StripeWebhook.receive!(webhook_env(body: charge_body, headers: { "Stripe-Signature" => "valid" }))
    assert_equal :failed, receipt.status
  end

  # --- reply! ---

  def test_reply_sets_the_body_and_implies_handled
    define_webhook(:SlackWebhook) do
      source :slack
      verify false
      dedup false
      route { payload["type"] }
    end
    define_webhook(:UrlVerification, parent: SlackWebhook) do
      on "url_verification"
      prop :challenge, String
      def perform = reply!(json: { challenge: challenge })
    end

    receipt = SlackWebhook.receive(webhook_env(
      body: JSON.generate("type" => "url_verification", "challenge" => "c123")
    ))
    assert_equal :handled, receipt.status
    assert_equal 200, receipt.http_status
    assert_equal({ "challenge" => "c123" }, JSON.parse(receipt.response_body))
    assert_equal "application/json", receipt.response_headers["Content-Type"]
  end

  def test_reply_raises_on_async_webhooks
    define_webhook(:AsyncReplier) do
      source :async_replier
      verify false
      dedup false
      mode :async
      def perform = reply!(json: {})
    end

    error = assert_raises(ArgumentError) { AsyncReplier.new.send(:reply!, json: {}) }
    assert_match(/the response already went out at 202/, error.message)
    assert_match(/Handshake webhooks are `mode :inline`/, error.message)
  end

  def test_an_unserializable_reply_becomes_a_failed_receipt_not_a_raise
    define_webhook(:CircularReplier) do
      source :circular
      verify false
      dedup false
      def perform
        cycle = {}
        cycle["self"] = cycle
        reply!(json: cycle)
      end
    end

    receipt = CircularReplier.receive(webhook_env(body: "{}"))
    assert_equal :failed, receipt.status
    assert_equal 500, receipt.http_status
    assert_kind_of Exception, receipt.exception
    assert_equal "", receipt.response_body
  end

  def test_reply_takes_exactly_one_of_json_or_body
    define_webhook(:BadReplier) do
      source :bad_replier
      verify false
      dedup false
      def perform = reply!
    end

    receipt = BadReplier.receive(webhook_env(body: "{}"))
    assert_equal :failed, receipt.status
    assert_match(/reply! takes exactly one of json: or body:/, receipt.exception.message)
  end

  def test_reply_content_type_must_be_a_non_blank_string
    define_webhook(:SymbolReplier) do
      source :symbol_replier
      verify false
      dedup false
      def perform = reply!(body: "<ok/>", content_type: :xml)
    end

    receipt = SymbolReplier.receive(webhook_env(body: "{}"))
    assert_equal :failed, receipt.status
    assert_match(/content_type: must be a non-blank String/, receipt.exception.message)
    assert_match(/:xml/, receipt.exception.message)
  end

  def test_a_routed_leaf_respond_override_is_honored
    define_dispatcher
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      on "charge.succeeded"
      respond do |receipt, response|
        response.status 204 if receipt.status == :handled
      end
      def perform = nil
    end

    receipt = deliver
    assert_equal :handled, receipt.status
    assert_equal 204, receipt.http_status

    # Early outcomes have no matched class — the owner's rendering applies.
    assert_equal 401, deliver(signature: "forged").http_status
  end

  # --- trusted pipeline: callbacks, transactions, custom layers ---

  def test_callbacks_wrap_perform
    define_dispatcher
    order = []
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      on "charge.succeeded"
      before { order << :before }
      after { order << :after }
      around do |continuation|
        order << :around_in
        continuation.call
        order << :around_out
      end
      define_method(:perform) { order << :perform }
    end

    deliver
    assert_equal %i[around_in before perform after around_out], order
  end

  def test_after_callbacks_are_skipped_on_error_dispositions
    define_dispatcher
    order = []
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      on "charge.succeeded"
      failure :payments_degraded
      before { order << :before }
      after { order << :after }
      define_method(:perform) { order << :perform && fail!(:payments_degraded) }
    end

    deliver
    assert_equal %i[before perform], order
  end

  def test_after_commit_runs_for_handled_deliveries
    define_dispatcher
    fired = []
    define_charge_succeeded { after_commit { fired << :committed } }

    deliver
    assert_equal [:committed], fired
  end

  def test_use_adds_custom_layers_to_the_trusted_pipeline
    define_dispatcher
    seen = []
    audit_layer = Class.new(Dex::Layer) do
      define_method(:call) do |ctx, &next_step|
        seen << ctx.operation.class.name
        next_step.call
      end
    end
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      on "charge.succeeded"
      use audit_layer, as: :audit
      def perform = nil
    end

    deliver
    assert_equal ["ChargeSucceeded"], seen
  end

  # --- endpoint requirements are boot errors, not receipts ---

  def test_receiving_on_a_routed_leaf_raises_prescriptively
    define_dispatcher
    define_charge_succeeded {}

    error = assert_raises(ArgumentError) { ChargeSucceeded.receive(webhook_env) }
    assert_match(/does not own an endpoint/, error.message)
    assert_match(/deliveries for it enter through StripeWebhook/, error.message)
  end

  def test_an_endpoint_without_verify_raises
    define_webhook(:NakedHook) do
      source :naked
      dedup false
      route { payload["type"] }
    end

    error = assert_raises(ArgumentError) { NakedHook.receive(webhook_env) }
    assert_match(/declares no verify/, error.message)
    assert_match(/`verify false` if the endpoint is genuinely secured elsewhere/, error.message)
  end

  def test_an_endpoint_without_a_dedup_stance_raises
    define_webhook(:ForgetfulHook) do
      source :forgetful
      verify false
      route { payload["type"] }
    end

    error = assert_raises(ArgumentError) { ForgetfulHook.receive(webhook_env) }
    assert_match(/declares no dedup stance/, error.message)
    assert_match(/at-least-once/, error.message)
  end

  def test_an_endpoint_without_a_source_raises
    define_webhook(:AnonymousHook) do
      verify false
      dedup false
    end

    error = assert_raises(ArgumentError) { AnonymousHook.receive(webhook_env) }
    assert_match(/declares no source/, error.message)
  end

  def test_dedup_without_a_configured_store_raises_at_boot
    define_webhook(:DedupedHook) do
      source :deduped
      verify false
      dedup { payload["id"] }
    end

    error = assert_raises(ArgumentError) { DedupedHook.receive(webhook_env) }
    assert_match(/no webhook_store is configured/, error.message)
    assert_match(/generate dex:webhook/, error.message)
  end
end
