# frozen_string_literal: true

require "test_helper"
require "digest"

# The process-wide singleton heartbeat scheduler. Uses the in-memory
# store so real renewals share state across the scheduler thread and the
# test thread (a :memory: SQLite connection would not).
class WebhookHeartbeatTest < Minitest::Test
  def delivery = Dex::Webhook::Delivery

  def setup
    super
    @store = Dex::Webhook::Store::Memory.new
    Dex.configure { |c| c.webhook_store = @store }
  end

  def teardown
    @store.clear!
    Dex.configure do |c|
      c.webhook_store = nil
      c.webhook_lease = 300
    end
    super
  end

  def claim!(id)
    delivery.claim(key: Digest::SHA256.hexdigest("stripe/#{id}"), attrs: {
      external_id: id, source: "stripe", webhook_class: "X", route_value: nil,
      received_at: Time.now.utc, snapshot: { "v" => 1 }
    })
  end

  def read(id) = @store.where(key: Digest::SHA256.hexdigest("stripe/#{id}")).first

  def test_a_short_lease_is_renewed_while_the_block_runs_past_expiry
    Dex.configure { |c| c.webhook_lease = 0.06 }
    claim = claim!("evt_1")
    before = read("evt_1").lease_until.to_time

    delivery.with_heartbeat(claim) { sleep 0.2 }

    after = read("evt_1").lease_until.to_time
    # The lease advanced — the singleton scheduler renewed it mid-block,
    # so a concurrent takeover never saw an expired lease.
    assert_operator after, :>, before
    assert_operator after, :>, Time.now.utc
  end

  def test_two_concurrent_claims_both_renew_through_the_single_scheduler
    Dex.configure { |c| c.webhook_lease = 0.06 }
    first = claim!("evt_1")
    second = claim!("evt_2")
    first_before = read("evt_1").lease_until.to_time
    second_before = read("evt_2").lease_until.to_time

    t1 = Thread.new { delivery.with_heartbeat(first) { sleep 0.2 } }
    t2 = Thread.new { delivery.with_heartbeat(second) { sleep 0.2 } }
    [t1, t2].each(&:join)

    assert_operator read("evt_1").lease_until.to_time, :>, first_before
    assert_operator read("evt_2").lease_until.to_time, :>, second_before
  end

  def test_a_fenced_claim_is_dropped_from_the_scheduler
    Dex.configure { |c| c.webhook_lease = 0.06 }
    claim = claim!("evt_1")

    delivery.with_heartbeat(claim) do
      # A takeover rotates the token, fencing the heartbeat's renewals out.
      @store.where(key: Digest::SHA256.hexdigest("stripe/evt_1"))
        .update_all(claim_token: "whc_thief")
      sleep 0.2
    end

    # The scheduler could not renew a fenced claim, so the thief's token
    # is untouched by the heartbeat.
    assert_equal "whc_thief", read("evt_1").claim_token
  end
end
