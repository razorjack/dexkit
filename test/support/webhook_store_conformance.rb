# frozen_string_literal: true

require "digest"

# The store conformance suite: every WebhookDelivery adapter proves the
# same claims, races, and transitions. Host tests provide #webhook_store
# and configure Dex.configuration.webhook_store in their setup.
module WebhookStoreConformance
  KEY = Digest::SHA256.hexdigest("stripe/evt_1")

  def delivery = Dex::Webhook::Delivery

  def claim!(key: KEY, klass_name: "RecoverHook", snapshot: { "v" => 1, "payload" => { "n" => 1 } })
    delivery.claim(key: key, attrs: {
      external_id: "evt_1", source: "stripe", webhook_class: klass_name,
      route_value: nil, received_at: Time.now.utc, snapshot: snapshot
    })
  end

  def read(key = KEY) = webhook_store.where(key: key).first

  def put(key = KEY, **attrs) = webhook_store.where(key: key).update_all(attrs)

  def outcome(status, code: nil, exception: nil)
    Dex::Webhook::Receiver::Outcome.new(status: status, code: code, exception: exception)
  end

  def define_recover_hook(&perform_block)
    define_webhook(:RecoverHook) do
      source :stripe
      verify false
      dedup false
      prop :n, Integer
      define_method(:perform, &perform_block)
    end
  end

  # --- claiming ---

  def test_claim_inserts_an_atomic_processing_row_with_snapshot
    result = claim!
    assert_equal :claimed, result[:status]

    record = read
    assert_equal "processing", record.status
    assert_match(/\Awhc_/, record.claim_token)
    assert record.lease_until.to_time > Time.now.utc
    assert_equal 0, record.attempts
    assert_equal "evt_1", record.external_id
    assert_equal({ "n" => 1 }, record.snapshot["payload"])
  end

  def test_completed_and_discarded_keys_are_duplicates
    first = claim!
    delivery.finalize(first, outcome(:handled))
    assert_equal :duplicate, claim![:status]

    second = claim!(key: Digest::SHA256.hexdigest("stripe/evt_2"))
    delivery.finalize(second, outcome(:discarded, code: :stale))
    assert_equal :duplicate, claim!(key: Digest::SHA256.hexdigest("stripe/evt_2"))[:status]
  end

  def test_a_live_lease_is_a_concurrent_delivery
    claim!
    result = claim!
    assert_equal :concurrent, result[:status]
    assert_operator result[:retry_after], :>=, 1
  end

  def test_an_expired_lease_is_taken_over_with_a_fresh_token
    first = claim!
    put(lease_until: Time.now.utc - 60, attempts: 2)

    second = claim!
    assert_equal :claimed, second[:status]
    refute_equal first[:token], second[:token]
    # A provider redelivery is a fresh delivery: the attempt budget resets.
    assert_equal 0, read.attempts
  end

  def test_a_stale_owner_is_fenced_out_of_terminal_transitions
    first = claim!
    put(lease_until: Time.now.utc - 60)
    second = claim!

    fenced = []
    subscription = Dex::Instrumentation.subscribe(:webhook_fenced) { |_event, payload| fenced << payload }

    refute delivery.finalize(first, outcome(:handled))
    assert_equal "processing", read.status
    assert_equal 1, fenced.size
    assert_equal KEY, fenced.first[:key]

    assert delivery.finalize(second, outcome(:handled))
    assert_equal "completed", read.status
  ensure
    Dex::Instrumentation.unsubscribe(subscription)
  end

  # --- terminal transitions ---

  def test_discard_records_the_code_and_terminal_time
    claim = claim!
    delivery.finalize(claim, outcome(:discarded, code: :unknown_order))

    record = read
    assert_equal "discarded", record.status
    assert_equal "unknown_order", record.code
    refute_nil record.terminal_at
  end

  def test_unauthorized_is_terminal_on_the_claim
    claim = claim!
    delivery.finalize(claim, outcome(:unauthorized))

    record = read
    assert_equal "discarded", record.status
    assert_equal "unauthorized", record.code
  end

  def test_a_failure_without_a_retry_releases_the_lease
    claim = claim!
    delivery.finalize(claim, outcome(:failed, exception: RuntimeError.new("boom")))

    record = read
    assert_equal "failed", record.status
    assert_equal 1, record.attempts
    assert_operator record.lease_until.to_time, :<=, Time.now.utc
    assert_equal "RuntimeError", record.error_class
    assert_equal "boom", record.error_message

    # Reclaimable immediately by the provider's own redelivery.
    assert_equal :claimed, claim![:status]
  end

  def test_a_scheduled_retry_renews_the_lease_through_the_retry_window
    claim = claim!
    next_retry = Time.now.utc + 120
    delivery.fail_claim(claim, code: nil, exception: RuntimeError.new("x"), next_retry_at: next_retry)

    record = read
    assert_equal "failed", record.status
    refute_nil record.next_retry_at
    assert_operator record.lease_until.to_time, :>, next_retry

    # Redeliveries answer busy while the retry is pending.
    assert_equal :concurrent, claim![:status]
  end

  def test_renew_extends_only_the_token_holders_lease
    claim = claim!
    assert delivery.renew(claim)
    refute delivery.renew(claim.merge(token: "whc_stale"))
  end

  def test_acquire_consumes_the_token_so_only_one_copy_wins
    claim = claim!

    first = delivery.acquire(claim.dup)
    refute_nil first
    refute_equal claim[:token], first[:token]

    # The second copy of an at-least-once queue delivery carries the same
    # original token — already spent.
    assert_nil delivery.acquire(claim.dup)

    # The winner's token stays live for its own transitions.
    assert delivery.finalize(first.merge(record: read), outcome(:handled))
    assert_equal "completed", read.status
  end

  def test_takeover_loses_when_the_owner_renews_after_the_lease_was_observed_expired
    claim = claim!
    put(lease_until: Time.now.utc - 60)
    stale_observation = read

    # The owner comes back between the contender's read and its CAS.
    # renew keeps the token, so only the lease observation can tell the
    # contender its view is stale.
    assert delivery.renew(claim)

    adapter = Dex::Webhook::Store.adapter_for(webhook_store)
    taken = adapter.cas_update(webhook_store, KEY,
      token: stale_observation.claim_token,
      allowed: Dex::Webhook::Delivery::TAKEOVER_STATUSES,
      lease: stale_observation.lease_until,
      set: { status: "processing", claim_token: "whc_thief" })
    refute taken
    assert_equal claim[:token], read.claim_token
  end

  def test_the_heartbeat_renews_the_lease_while_work_runs
    claim = claim!
    renewals = 0
    Dex.configure { |c| c.webhook_lease = 0.05 }
    delivery.stub(:renew, ->(*) { renewals += 1 }) do
      delivery.with_heartbeat(claim) { sleep 0.15 }
    end
    assert_operator renewals, :>=, 1
  ensure
    Dex.configure { |c| c.webhook_lease = 300 }
  end

  # --- recovery re-drives each abandoned state ---

  def test_recover_reruns_a_delivery_whose_owner_died_mid_run
    runs = []
    define_recover_hook { runs << n }
    claim!(snapshot: { "v" => 1, "payload" => { "n" => 7 } })
    put(lease_until: Time.now.utc - 60)

    stats = delivery.recover
    assert_equal 1, stats[:rerun]
    assert_equal [7], runs
    assert_equal "completed", read.status
  end

  def test_recover_redrives_a_failed_row_with_a_due_retry
    runs = []
    define_recover_hook { runs << n }
    claim!(snapshot: { "v" => 1, "payload" => { "n" => 3 } })
    put(status: "failed", attempts: 1, next_retry_at: Time.now.utc - 5,
      lease_until: Time.now.utc - 5)

    stats = delivery.recover
    assert_equal 1, stats[:rerun]
    assert_equal [3], runs
    assert_equal "completed", read.status
  end

  def test_recover_abandons_failures_past_their_retry_budget
    define_recover_hook { nil }
    claim!
    put(status: "failed", attempts: 1, next_retry_at: nil, lease_until: Time.now.utc - 5)

    stats = delivery.recover
    assert_equal 1, stats[:abandoned]
    assert_equal "abandoned", read.status
    refute_nil read.terminal_at
  end

  def test_recover_skips_rows_whose_class_is_gone
    claim!(klass_name: "VanishedWebhookClass")
    put(lease_until: Time.now.utc - 60)

    stats = delivery.recover
    assert_equal 1, stats[:skipped]
    assert_equal "processing", read.status
  end

  def test_recover_is_idempotent
    runs = []
    define_recover_hook { runs << n }
    claim!(snapshot: { "v" => 1, "payload" => { "n" => 1 } })
    put(lease_until: Time.now.utc - 60)

    delivery.recover
    stats = delivery.recover
    assert_equal 0, stats[:rerun]
    assert_equal [1], runs
  end

  # --- retention ---

  def test_prune_removes_terminal_rows_past_their_windows
    completed = claim!
    delivery.finalize(completed, outcome(:handled))
    put(terminal_at: Time.now.utc - (40 * 86_400))

    fresh_key = Digest::SHA256.hexdigest("stripe/evt_fresh")
    fresh = claim!(key: fresh_key)
    delivery.finalize(fresh, outcome(:handled))

    stats = delivery.prune
    assert_equal 1, stats[:completed]
    assert_nil read
    refute_nil read(fresh_key)
  end
end
