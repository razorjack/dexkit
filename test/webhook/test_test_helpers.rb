# frozen_string_literal: true

require "test_helper"
require "dex/webhook/test_helpers"

class WebhookTestHelpersTest < Minitest::Test
  include Dex::Webhook::TestHelpers

  def webhook_fixture_path
    File.expand_path("../fixtures/webhooks", __dir__)
  end

  def define_stripe(&perform_block)
    define_webhook(:StripeWebhook) do
      source :stripe
      verify { headers["Stripe-Signature"].to_s.include?("v1=valid") }
      route { payload["type"] }
      dedup false
    end
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      on "charge.succeeded"
      prop :charge_id, String, at: "data.object.id"
      prop :amount, Integer, at: "data.object.amount"
      discard :unknown_order
      define_method(:perform, &perform_block)
    end
  end

  def payload(type: "charge.succeeded")
    { "id" => "evt_1", "type" => type,
      "data" => { "object" => { "id" => "ch_9", "amount" => 4999 } } }
  end

  # --- deliver_verified: the everyday unit-test tool ---

  def test_deliver_verified_bypasses_only_verification
    define_stripe { nil }
    self.class.testing ChargeSucceeded

    receipt = deliver_verified(payload: payload)
    assert_handled receipt
    assert_equal ChargeSucceeded, receipt.webhook_class
  ensure
    self.class.instance_variable_set(:@_dex_webhook_subject, nil)
  end

  def test_deliver_verified_still_runs_extraction
    define_stripe { nil }
    receipt = deliver_verified(payload: { "type" => "charge.succeeded" }, to: ChargeSucceeded)
    assert_malformed receipt
  end

  def test_deliver_resolves_the_endpoint_owner_from_a_routed_leaf
    seen = {}
    define_stripe { seen[:charge_id] = charge_id }

    receipt = deliver_verified(payload: payload, to: ChargeSucceeded)
    assert_handled receipt
    assert_equal "ch_9", seen[:charge_id]
  end

  def test_deliver_without_a_subject_raises_prescriptively
    error = assert_raises(ArgumentError) { deliver_verified(payload: {}) }
    assert_match(/Declare `testing MyWebhook`/, error.message)
  end

  # --- deliver_webhook: the real flow, verification included ---

  def test_deliver_webhook_runs_verification
    define_stripe { nil }
    receipt = deliver_webhook(payload: payload, to: ChargeSucceeded)
    assert_rejected receipt

    receipt = deliver_webhook(payload: payload, to: ChargeSucceeded,
      headers: { "Stripe-Signature" => "t=1,v1=valid" })
    assert_handled receipt
  end

  # --- raw fixtures ---

  def test_fixture_request_replays_raw_bytes_with_headers
    seen = {}
    define_stripe { seen[:props] = [charge_id, amount] }

    receipt = deliver_webhook(fixture_request("stripe/charge_succeeded.raw"), to: ChargeSucceeded)
    assert_handled receipt
    assert_equal ["ch_42", 4999], seen[:props]
  end

  def test_fixture_request_preserves_the_exact_body_bytes
    fixture = fixture_request("stripe/charge_succeeded.raw")
    assert_equal "POST", fixture.method
    assert_equal "https://app.example.com/webhooks/stripe", fixture.url
    assert_equal "t=1492774577,v1=valid", fixture.headers["Stripe-Signature"]
    assert fixture.body.start_with?(%({"id":"evt_fixture_1"))
  end

  def test_fixture_request_names_the_missing_file
    error = assert_raises(ArgumentError) { fixture_request("stripe/nope.raw") }
    assert_match(/Webhook fixture not found/, error.message)
    assert_match(/stripe\/nope\.raw/, error.message)
  end

  def test_headerless_json_body_with_a_blank_line_is_kept_whole
    # The brace/quote-bearing first line must never parse as a header, so
    # the entire file — blank line included — is preserved as the body.
    fixture = fixture_request("edge/headerless_json.raw")
    assert_empty fixture.headers
    assert_equal %({"id": "evt_1"}\n\n{"more": "data"}), fixture.body
  end

  def test_every_receipt_status_has_a_working_predicate
    Dex::Webhook::Receipt::STATUSES.each do |status|
      receipt = Dex::Webhook::Receipt.new(status: status, code: nil, http_status: 200,
        webhook_class: nil, execution_id: "wh_x", delivery_id: nil,
        response_headers: {}, response_body: "", exception: nil)
      assert receipt.public_send(:"#{status}?"), "#{status}? should be true for #{status}"
      (Dex::Webhook::Receipt::STATUSES - [status]).each do |other|
        refute receipt.public_send(:"#{other}?"), "#{other}? should be false for #{status}"
      end
    end
  end

  # --- assertions ---

  def test_assertions_match_their_statuses
    define_stripe { discard!(:unknown_order) }

    assert_discarded deliver_verified(payload: payload, to: ChargeSucceeded), :unknown_order
    assert_unmatched deliver_verified(payload: payload(type: "invoice.paid"), to: ChargeSucceeded)
    assert_rejected deliver_webhook(payload: payload, to: ChargeSucceeded)
  end

  def test_assert_failed_checks_status_and_optional_code
    define_webhook(:StripeWebhook) do
      source :stripe
      verify false
      route { payload["type"] }
      dedup false
    end
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      on "charge.succeeded"
      failure :payments_degraded
      def perform = fail!(:payments_degraded)
    end

    receipt = deliver_verified(payload: payload, to: ChargeSucceeded)
    assert_failed receipt
    assert_failed receipt, :payments_degraded
  end

  def test_assert_oversized_and_assert_unauthorized
    define_stripe { raise Dex::NotAuthorized.new(operation: "Order::MarkPaid") }
    assert_unauthorized deliver_verified(payload: payload, to: ChargeSucceeded)

    # Oversized is an env-boundary outcome, so deliver a Rack env whose
    # body exceeds the limit rather than a pre-built request.
    Dex.configure { |c| c.webhook_max_body_size = 4 }
    assert_oversized deliver_verified(webhook_env(body: "toolong"), to: ChargeSucceeded)
  ensure
    Dex.configure { |c| c.webhook_max_body_size = 1_048_576 }
  end

  def test_failed_assertion_messages_carry_the_captured_exception
    define_stripe { raise "kaboom" }

    receipt = deliver_verified(payload: payload, to: ChargeSucceeded)
    error = assert_raises(Minitest::Assertion) { assert_handled(receipt) }
    assert_match(/Expected receipt status :handled, got :failed/, error.message)
    assert_match(/RuntimeError: kaboom/, error.message)
  end

  def test_testing_rejects_non_webhook_classes
    error = assert_raises(ArgumentError) { self.class.testing(String) }
    assert_match(/testing expects a Dex::Webhook subclass/, error.message)
  end
end
