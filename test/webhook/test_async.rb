# frozen_string_literal: true

require "test_helper"

class WebhookAsyncTest < Minitest::Test
  include ActiveJob::TestHelper

  def setup
    super
    setup_webhook_database
    Dex.configure { |c| c.webhook_store = WebhookDeliveryRecord }
  end

  def teardown
    Dex.configure do |c|
      c.webhook_store = nil
      c.principal_loader = nil
    end
    super
  end

  def define_async_stripe(retries: nil, &perform_block)
    define_webhook(:StripeWebhook) do
      source :stripe
      verify false
      route { payload["type"] }
      dedup { payload["id"] }
    end
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      on "charge.succeeded"
      mode :async, queue: "webhooks"
      self.retries(retries) if retries
      prop :charge_id, String, at: "data.object.id"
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

  def row(id: "evt_1")
    WebhookDeliveryRecord.where(external_id: id).first
  end

  def run_job(attempt: 1, token: nil, webhook_class: "ChargeSucceeded")
    record = WebhookDeliveryRecord.first
    Dex::Webhook::Job.new.perform(
      delivery_key: record.key,
      claim_token: token || record.claim_token,
      webhook_class: webhook_class,
      attempt: attempt
    )
  end

  # --- persist-then-ack ---

  def test_async_answers_202_after_claiming_and_snapshotting
    ran = false
    define_async_stripe { ran = true }

    receipt = deliver
    assert_equal :accepted, receipt.status
    assert_equal 202, receipt.http_status
    refute ran

    record = row
    assert_equal "processing", record.status
    assert_equal({ "id" => "ch_9" }, record.snapshot.dig("payload", "data", "object"))

    job = enqueued_jobs.last
    assert_equal "webhooks", job[:queue]
    assert_equal record.key, job[:args].first["delivery_key"]
    assert_equal record.claim_token, job[:args].first["claim_token"]
  end

  def test_enqueue_failure_answers_500_and_leaves_the_claim_recoverable
    define_async_stripe { nil }

    Dex::Webhook::Delivery.stub(:enqueue, ->(*, **) { raise "queue down" }) do
      receipt = deliver
      assert_equal :failed, receipt.status
      assert_equal 500, receipt.http_status
      assert_equal "queue down", receipt.exception.message
    end
    # The snapshot row is the outbox: it stays claimed, and recover
    # re-enqueues it once the lease expires.
    assert_equal "processing", row.status

    WebhookDeliveryRecord.update_all(lease_until: Time.now.utc - 60)
    stats = Dex::Webhook.recover
    assert_equal 1, stats[:reenqueued]
    perform_enqueued_jobs
    assert_equal "completed", row.status
  end

  def test_async_without_dedup_claims_a_synthetic_key
    define_webhook(:FireAndForget) do
      source :faf
      verify false
      dedup false
      mode :async
      def perform = nil
    end

    receipt = FireAndForget.receive(webhook_env(body: "{}"))
    assert_equal :accepted, receipt.status
    record = WebhookDeliveryRecord.first
    assert_equal "processing", record.status
    assert_nil record.external_id
  end

  # --- the worker side ---

  def test_the_worker_runs_from_the_snapshot_with_the_default_actor
    seen = {}
    define_async_stripe do
      seen[:charge_id] = charge_id
      seen[:actor] = Dex.actor
      seen[:trace] = Dex::Trace.to_s
      seen[:delivery_id] = metadata.delivery_id
    end

    deliver
    perform_enqueued_jobs

    assert_equal "ch_9", seen[:charge_id]
    assert_equal({ type: "webhook", id: "stripe" }, seen[:actor])
    assert_equal "webhook:stripe > ChargeSucceeded [webhook]", seen[:trace]
    assert_equal "evt_1", seen[:delivery_id]
    assert_equal "completed", row.status
  end

  def test_worker_revalidates_props_against_the_current_contract
    define_async_stripe { nil }
    deliver

    Dex::Webhook.deregister(ChargeSucceeded)
    Object.send(:remove_const, :ChargeSucceeded)
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      on "charge.succeeded"
      mode :async
      prop :order_ref, String, at: "data.object.order"
      def perform = nil
    end
    Dex::Webhook.reset_routing!

    error = assert_raises(Dex::InvalidInput) { run_job }
    assert_match(/requires prop :order_ref/, error.message)
    record = row
    assert_equal "failed", record.status
    assert_equal "Dex::InvalidInput", record.error_class
  end

  def test_duplicate_queue_deliveries_execute_perform_exactly_once
    runs = 0
    define_async_stripe { runs += 1 }
    deliver

    queued_token = row.claim_token
    run_job(token: queued_token)
    run_job(token: queued_token) # the at-least-once duplicate

    assert_equal 1, runs
    assert_equal "completed", row.status
  end

  def test_the_worker_runs_the_class_recorded_on_the_claim_not_the_queue_payload
    define_async_stripe { nil }
    define_webhook(:ImpostorHook, parent: StripeWebhook) { on "impostor.event" }
    deliver

    error = assert_raises(ArgumentError) { run_job(webhook_class: "ImpostorHook") }
    assert_match(/enqueued for ImpostorHook/, error.message)
    assert_match(/belongs to "ChargeSucceeded"/, error.message)
    assert_equal "processing", row.status
  end

  def test_a_stale_job_after_takeover_is_fenced_out
    ran = false
    define_async_stripe { ran = true }
    deliver

    stale_token = row.claim_token
    WebhookDeliveryRecord.where(external_id: "evt_1").update_all(claim_token: "whc_newowner")

    run_job(token: stale_token)
    refute ran
    assert_equal "processing", row.status
    assert_equal "whc_newowner", row.claim_token
  end

  def test_a_job_lost_after_202_is_re_driven_by_recover
    runs = []
    define_async_stripe { runs << charge_id }
    deliver
    clear_enqueued_jobs
    WebhookDeliveryRecord.update_all(lease_until: Time.now.utc - 60)

    stats = Dex::Webhook.recover
    assert_equal 1, stats[:reenqueued]

    perform_enqueued_jobs
    assert_equal ["ch_9"], runs
    assert_equal "completed", row.status
  end

  # --- retries ---

  def test_failures_schedule_retries_with_next_retry_at_on_the_claim
    define_async_stripe(retries: 2) { raise "flaky" }
    deliver

    retrying = []
    subscription = Dex::Instrumentation.subscribe(:webhook_retrying) { |_e, p| retrying << p }

    clear_enqueued_jobs
    run_job(attempt: 1)

    record = row
    assert_equal "failed", record.status
    assert_equal 1, record.attempts
    refute_nil record.next_retry_at
    assert_operator record.lease_until.to_time, :>, record.next_retry_at.to_time
    assert_equal 1, retrying.size
    assert_equal 1, retrying.first[:attempt_number]
    assert_equal 1, enqueued_jobs.size
    assert_equal 2, enqueued_jobs.last[:args].first["attempt"]
  ensure
    Dex::Instrumentation.unsubscribe(subscription)
  end

  def test_the_worker_payload_is_deep_frozen_like_inline
    seen = {}
    define_async_stripe { seen[:frozen] = [payload.frozen?, payload["data"].frozen?] }

    deliver
    perform_enqueued_jobs
    assert_equal [true, true], seen[:frozen]
  end

  def test_terminal_worker_failures_fire_webhook_failed
    define_async_stripe(retries: 1) { raise "always broken" }
    deliver

    failed = []
    subscription = Dex::Instrumentation.subscribe(:webhook_failed) { |_e, p| failed << p }

    run_job(attempt: 1) # intermediate: retried, not terminal
    assert_empty failed

    assert_raises(RuntimeError) { run_job(attempt: 2) }
    assert_equal 1, failed.size
    assert_equal "always broken", failed.first[:exception].message
    assert_equal ChargeSucceeded, failed.first[:class]
    assert_equal "evt_1", failed.first[:delivery_id]
    assert_equal :stripe, failed.first[:source]
  ensure
    Dex::Instrumentation.unsubscribe(subscription)
  end

  def test_exhausted_retries_fail_loudly_and_recover_abandons
    define_async_stripe(retries: 1) { raise "always broken" }
    deliver

    run_job(attempt: 1) # schedules the retry
    error = assert_raises(RuntimeError) { run_job(attempt: 2) }
    assert_equal "always broken", error.message

    record = row
    assert_equal "failed", record.status
    assert_equal 2, record.attempts
    assert_nil record.next_retry_at

    stats = Dex::Webhook.recover
    assert_equal 1, stats[:abandoned]
    assert_equal "abandoned", row.status
  end

  # --- identity restoration ---

  def test_a_custom_actor_restores_through_the_principal_loader
    Dex.configure { |c| c.principal_loader = ->(descriptor) { { type: "tenant", id: descriptor[:id] } } }
    seen = {}
    define_webhook(:TenantHook) do
      source :acme
      verify false
      dedup { payload["id"] }
      mode :async
      actor { { type: :tenant, id: payload["account"] } }
      define_method(:perform) { seen[:actor] = Dex.actor }
    end

    receipt = TenantHook.receive(webhook_env(body: JSON.generate("id" => "d1", "account" => "acct_9")))
    assert_equal :accepted, receipt.status
    assert_equal({ "type" => "tenant", "id" => "acct_9" }, WebhookDeliveryRecord.first.snapshot["actor"])

    perform_enqueued_jobs
    assert_equal({ type: "tenant", id: "acct_9" }, seen[:actor])
    assert_equal "completed", WebhookDeliveryRecord.first.status
  end

  def test_a_missing_loader_on_the_worker_fails_closed_as_a_terminal_denial
    Dex.configure { |c| c.principal_loader = ->(descriptor) { { type: "tenant", id: descriptor[:id] } } }
    ran = false
    define_webhook(:TenantHook) do
      source :acme
      verify false
      dedup { payload["id"] }
      mode :async
      actor { { type: :tenant, id: payload["account"] } }
      define_method(:perform) { ran = true }
    end
    TenantHook.receive(webhook_env(body: JSON.generate("id" => "d1", "account" => "acct_9")))

    Dex.configure { |c| c.principal_loader = nil }
    perform_enqueued_jobs

    refute ran
    record = WebhookDeliveryRecord.first
    assert_equal "discarded", record.status
    assert_equal "unauthorized", record.code
  end

  def test_a_nil_loader_result_is_a_denial
    Dex.configure { |c| c.principal_loader = ->(_descriptor) {} }
    define_webhook(:TenantHook) do
      source :acme
      verify false
      dedup { payload["id"] }
      mode :async
      actor { { type: :tenant, id: payload["account"] } }
      def perform = nil
    end
    TenantHook.receive(webhook_env(body: JSON.generate("id" => "d1", "account" => "acct_9")))

    perform_enqueued_jobs
    record = WebhookDeliveryRecord.first
    assert_equal "discarded", record.status
    assert_equal "unauthorized", record.code
  end

  def test_a_perform_raising_not_implemented_error_finalizes_the_claim_as_failed
    define_async_stripe { raise NotImplementedError, "not done yet" }
    deliver

    assert_raises(NotImplementedError) { run_job }
    record = row
    assert_equal "failed", record.status
    assert_equal "NotImplementedError", record.error_class
  end

  # --- worker-side instrumentation ---

  def test_a_successful_worker_run_emits_webhook_finished
    define_async_stripe { nil }
    deliver

    finished = []
    sub = Dex::Instrumentation.subscribe(:webhook_finished) { |_e, p| finished << p }
    run_job
    assert_equal 1, finished.size
    assert_equal :handled, finished.first[:status]
    assert_equal ChargeSucceeded, finished.first[:class]
    assert_equal "evt_1", finished.first[:delivery_id]
    assert_equal 1, finished.first[:attempt]
    assert_match(/\Awh_/, finished.first[:execution_id])
    assert_kind_of Float, finished.first[:duration_ms]
  ensure
    Dex::Instrumentation.unsubscribe(sub)
  end

  def test_a_terminal_declared_failure_without_an_exception_still_fires_webhook_failed
    define_async_stripe(retries: 1) { fail!(:payments_degraded) }
    deliver

    failed = []
    sub = Dex::Instrumentation.subscribe(:webhook_failed) { |_e, p| failed << p }
    run_job(attempt: 1) # schedules a retry — intermediate, not terminal
    assert_empty failed

    run_job(attempt: 2) # budget exhausted — terminal, no exception
    assert_equal 1, failed.size
    assert_nil failed.first[:exception]
    assert_equal :payments_degraded, failed.first[:code]
  ensure
    Dex::Instrumentation.unsubscribe(sub)
  end

  def test_recover_and_prune_emit_their_own_events
    define_async_stripe { nil }
    deliver
    WebhookDeliveryRecord.update_all(lease_until: Time.now.utc - 60)

    recovered = []
    pruned = []
    r = Dex::Instrumentation.subscribe(:webhook_recovered) { |_e, p| recovered << p }
    p = Dex::Instrumentation.subscribe(:webhook_pruned) { |_e, pl| pruned << pl }

    Dex::Webhook.recover
    Dex::Webhook.prune
    assert_equal 1, recovered.size
    assert_equal 1, recovered.first[:reenqueued]
    assert_equal 1, pruned.size
    assert recovered.first.key?(:abandoned)
    assert pruned.first.key?(:completed)
  ensure
    Dex::Instrumentation.unsubscribe(r)
    Dex::Instrumentation.unsubscribe(p)
  end

  def test_a_raising_loader_is_a_retryable_infrastructure_failure
    Dex.configure { |c| c.principal_loader = ->(_descriptor) { raise "identity service down" } }
    define_webhook(:TenantHook) do
      source :acme
      verify false
      dedup { payload["id"] }
      mode :async
      actor { { type: :tenant, id: payload["account"] } }
      def perform = nil
    end
    TenantHook.receive(webhook_env(body: JSON.generate("id" => "d1", "account" => "acct_9")))

    error = assert_raises(RuntimeError) { perform_enqueued_jobs }
    assert_equal "identity service down", error.message
    assert_equal "failed", WebhookDeliveryRecord.first.status
  end
end
