# frozen_string_literal: true

require "test_helper"
require_relative "../support/webhook_store_conformance"

class WebhookStoreActiveRecordTest < Minitest::Test
  include WebhookStoreConformance

  def setup
    super
    setup_webhook_database
    Dex.configure { |c| c.webhook_store = WebhookDeliveryRecord }
  end

  def teardown
    Dex.configure { |c| c.webhook_store = nil }
    super
  end

  def webhook_store = WebhookDeliveryRecord
end
