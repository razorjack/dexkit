# frozen_string_literal: true

require "test_helper"
require_relative "../support/webhook_store_conformance"

# Runs the store conformance suite against the Mongoid adapter.
# Gated behind DEX_MONGOID_TESTS=1 (skips otherwise).
class WebhookMongoidStoreTest < Minitest::Test
  include WebhookStoreConformance

  def setup
    super
    setup_mongoid_webhook_database
    Dex.configure { |c| c.webhook_store = MongoWebhookDelivery }
  end

  def teardown
    Dex.configure { |c| c.webhook_store = nil }
    super
  end

  def webhook_store = MongoWebhookDelivery
end
