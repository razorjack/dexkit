# frozen_string_literal: true

require "test_helper"

class WebhookDedupTest < Minitest::Test
  def setup
    super
    setup_webhook_database
    Dex.configure { |c| c.webhook_store = WebhookDeliveryRecord }
  end

  def teardown
    Dex.configure { |c| c.webhook_store = nil }
    super
  end

  def define_stripe(&perform_block)
    define_webhook(:StripeWebhook) do
      source :stripe
      verify false
      route { payload["type"] }
      dedup { payload["id"] }
    end
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      on "charge.succeeded"
      prop :charge_id, String, at: "data.object.id"
      discard :unknown_order
      failure :payments_degraded
      define_method(:perform, &perform_block)
    end
  end

  def body(id: "evt_1")
    JSON.generate("id" => id, "type" => "charge.succeeded",
      "data" => { "object" => { "id" => "ch_9" } })
  end

  def deliver(id: "evt_1")
    StripeWebhook.receive(webhook_env(body: body(id: id)))
  end

  def record(id: "evt_1")
    WebhookDeliveryRecord.where(external_id: id).first
  end

  def test_a_replay_is_acked_and_ignored
    runs = 0
    define_stripe { runs += 1 }

    first = deliver
    second = deliver
    assert_equal :handled, first.status
    assert_equal :duplicate, second.status
    assert_equal 200, second.http_status
    assert_equal 1, runs
    assert_equal "evt_1", second.delivery_id
  end

  def test_the_claim_row_records_the_delivery
    define_stripe { nil }
    deliver

    row = record
    assert_equal "completed", row.status
    assert_equal "stripe", row.source
    assert_equal "ChargeSucceeded", row.webhook_class
    assert_equal "charge.succeeded", row.route_value
    assert_equal Digest::SHA256.hexdigest("stripe/evt_1"), row.key
    # The snapshot stores the parsed payload only — props are re-extracted
    # from it on redrive, never persisted.
    assert_equal "ch_9", row.snapshot.dig("payload", "data", "object", "id")
    refute row.snapshot.key?("props")
  end

  def test_a_nil_dedup_key_is_malformed
    define_stripe { nil }
    receipt = StripeWebhook.receive(webhook_env(body: JSON.generate(
      "type" => "charge.succeeded", "data" => { "object" => { "id" => "ch_9" } }
    )))
    assert_equal :malformed, receipt.status
    assert_equal 0, WebhookDeliveryRecord.count
  end

  def test_discard_is_recorded_on_the_claim
    define_stripe { discard!(:unknown_order) }
    receipt = deliver
    assert_equal :discarded, receipt.status
    assert_equal "discarded", record.status
    assert_equal "unknown_order", record.code
  end

  def test_a_concurrent_delivery_answers_503_with_retry_after
    define_stripe { nil }
    Dex::Webhook::Delivery.claim(
      key: Digest::SHA256.hexdigest("stripe/evt_1"),
      attrs: { external_id: "evt_1", source: "stripe" }
    )

    receipt = deliver
    assert_equal :concurrent, receipt.status
    assert_equal 503, receipt.http_status
    assert_operator receipt.response_headers["Retry-After"].to_i, :>=, 1
  end

  def test_a_failed_delivery_is_reclaimable_on_redelivery
    attempts = []
    define_stripe do
      attempts << 1
      fail!(:payments_degraded) if attempts.size == 1
    end

    first = deliver
    assert_equal :failed, first.status
    assert_equal "failed", record.status
    assert_equal "payments_degraded", record.code
    assert_equal 1, record.attempts

    second = deliver
    assert_equal :handled, second.status
    assert_equal "completed", record.status
    assert_equal 2, attempts.size
  end

  def test_an_unauthorized_delivery_is_terminal_so_redeliveries_are_duplicates
    define_stripe { raise Dex::NotAuthorized.new(operation: "Order::MarkPaid") }

    first = deliver
    assert_equal :unauthorized, first.status
    assert_equal "unauthorized", record.code

    second = deliver
    assert_equal :duplicate, second.status
  end

  def test_unsnapshotable_parser_output_fails_loudly
    define_webhook(:WeirdHook) do
      source :weird
      verify false
      dedup { "always" }
      parses { |_raw| { "when" => Time.now } }
      def perform = nil
    end

    receipt = WeirdHook.receive(webhook_env(body: "x"))
    assert_equal :failed, receipt.status
    assert_match(/cannot be snapshotted/, receipt.exception.message)
    assert_match(/JSON-primitive/, receipt.exception.message)
  end
end
