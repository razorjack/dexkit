# frozen_string_literal: true

require "test_helper"
require_relative "../support/webhook_store_conformance"

# Runs the store conformance suite against the in-memory test store, and
# proves a dedup-declaring webhook is unit-testable with zero database.
class WebhookMemoryStoreTest < Minitest::Test
  include WebhookStoreConformance

  def setup
    super
    @store = Dex::Webhook::Store::Memory.new
    Dex.configure { |c| c.webhook_store = @store }
  end

  def teardown
    @store.clear!
    Dex.configure { |c| c.webhook_store = nil }
    super
  end

  def webhook_store = @store

  # --- Memory-specific: dedup without a migrated table ---

  def test_dedup_webhook_receives_with_only_the_memory_store
    runs = 0
    define_webhook(:StripeWebhook) do
      source :stripe
      verify false
      dedup { payload["id"] }
      prop :charge_id, String, at: "data.object.id"
      define_method(:perform) { runs += 1 }
    end

    body = JSON.generate("id" => "evt_1", "data" => { "object" => { "id" => "ch_9" } })
    assert_equal :handled, StripeWebhook.receive(webhook_env(body: body)).status
    assert_equal :duplicate, StripeWebhook.receive(webhook_env(body: body)).status
    assert_equal 1, runs
  end

  def test_configuration_accepts_a_memory_store_without_the_model_duck_check
    Dex.configure { |c| c.webhook_store = Dex::Webhook::Store::Memory.new }
    assert_kind_of Dex::Webhook::Store::Memory, Dex.configuration.webhook_store
  end
end
