# frozen_string_literal: true

require "test_helper"

class WebhookInstrumentationTest < Minitest::Test
  def setup
    super
    @events = []
    @subscription = Dex::Instrumentation.subscribe(
      :webhook_received, :webhook_finished, :webhook_failed
    ) { |event, payload| @events << [event, payload] }
  end

  def teardown
    Dex::Instrumentation.unsubscribe(@subscription)
    super
  end

  def define_stripe(&perform_block)
    define_webhook(:StripeWebhook) do
      source :stripe
      verify { headers["Stripe-Signature"] == "valid" }
      route { payload["type"] }
      dedup false
    end
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      on "charge.succeeded"
      prop :charge_id, String, at: "data.object.id"
      failure :payments_degraded
      define_method(:perform, &perform_block)
    end
  end

  def deliver(signature: "valid")
    StripeWebhook.receive(webhook_env(
      body: JSON.generate("type" => "charge.succeeded",
        "data" => { "object" => { "id" => "ch_9" } }),
      headers: { "Stripe-Signature" => signature }
    ))
  end

  def find(name) = @events.find { |event, _| event == name }&.last

  def test_received_and_finished_bracket_every_delivery
    define_stripe { nil }
    deliver

    received = find(:webhook_received)
    assert_equal :stripe, received[:source]
    assert_equal StripeWebhook, received[:class]
    assert_match(/\Awh_/, received[:execution_id])

    finished = find(:webhook_finished)
    assert_equal :handled, finished[:status]
    assert_equal "charge.succeeded", finished[:route]
    assert_equal ChargeSucceeded, finished[:class]
    assert_equal({ type: "webhook", id: "stripe" }, finished[:actor])
    assert_match(/\Atr_/, finished[:trace_id])
    assert_kind_of Float, finished[:duration_ms]
    assert_nil find(:webhook_failed)
  end

  def test_finished_payloads_are_value_blind
    define_stripe { nil }
    deliver

    finished = find(:webhook_finished)
    refute finished.key?(:payload)
    refute finished.key?(:props)
    refute finished.key?(:body)
    refute finished.key?(:headers)
  end

  def test_rejection_is_a_finished_status_with_no_detail
    define_stripe { nil }
    deliver(signature: "forged")

    finished = find(:webhook_finished)
    assert_equal :rejected, finished[:status]
    assert_nil find(:webhook_failed)
  end

  def test_failed_fires_additionally_with_the_exception
    define_stripe { raise "kaboom" }
    deliver

    failed = find(:webhook_failed)
    assert_equal :failed, failed[:status]
    assert_equal "kaboom", failed[:exception].message

    finished = find(:webhook_finished)
    assert_equal :failed, finished[:status]
    refute finished.key?(:exception)
  end

  def test_declared_error_dispositions_carry_the_code_without_webhook_failed
    define_stripe { fail!(:payments_degraded) }
    deliver

    finished = find(:webhook_finished)
    assert_equal :failed, finished[:status]
    assert_equal :payments_degraded, finished[:code]
    assert_nil find(:webhook_failed)
  end
end
