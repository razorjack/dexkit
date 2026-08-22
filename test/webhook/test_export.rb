# frozen_string_literal: true

require "test_helper"

class WebhookExportTest < Minitest::Test
  def define_stripe
    define_webhook(:StripeWebhook) do
      source :stripe
      verify { true }
      route { payload["type"] }
      dedup { payload["id"] }
    end
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      description "Stripe confirmed a charge was collected"
      on "charge.succeeded", "charge.captured"
      mode :async, queue: "webhooks"
      retries 3
      prop :charge_id, String, at: "data.object.id", desc: "Stripe charge id"
      prop? :receipt_email, String, at: "data.object.receipt_email"
      discard :unknown_order
      failure :payments_degraded
      def perform = nil
    end
  end

  def test_to_h_exposes_the_full_declaration_surface
    define_stripe
    hash = ChargeSucceeded.to_h

    assert_equal "ChargeSucceeded", hash[:name]
    assert_equal "Stripe confirmed a charge was collected", hash[:description]
    assert_equal :stripe, hash[:source]
    assert_equal ["charge.succeeded", "charge.captured"], hash[:on]
    assert_equal :async, hash[:mode]
    assert_equal "webhooks", hash[:queue]
    assert_equal 3, hash[:retries]
    assert_equal true, hash[:dedup]
    assert_equal [:unknown_order], hash[:discard]
    assert_equal [:payments_degraded], hash[:failure]

    charge_id = hash[:props][:charge_id]
    assert_equal "String", charge_id[:type]
    assert_equal true, charge_id[:required]
    assert_equal "$.data.object.id", charge_id[:at]
    assert_equal "Stripe charge id", charge_id[:desc]
    assert_equal false, hash[:props][:receipt_email][:required]
  end

  def test_rescue_from_codes_appear_in_the_error_catalog
    define_stripe
    ChargeSucceeded.rescue_from Timeout::Error, as: :upstream_timeout

    assert_includes ChargeSucceeded.to_h[:failure], :upstream_timeout
    assert_includes ChargeSucceeded.to_h[:failure], :payments_degraded
  end

  def test_dedup_false_exports_as_an_explicit_stance
    define_webhook(:PlainHook) do
      source :plain
      verify false
      dedup false
      def perform = nil
    end
    assert_equal false, PlainHook.to_h[:dedup]
  end

  def test_json_schema_describes_normalized_props_with_x_dex_at
    define_stripe
    schema = ChargeSucceeded.contract.to_json_schema(section: :props)

    assert_equal "https://json-schema.org/draft/2020-12/schema", schema[:$schema]
    assert_equal "ChargeSucceeded", schema[:title]
    assert_equal "object", schema[:type]
    assert_equal false, schema[:additionalProperties]
    assert_equal ["charge_id"], schema[:required]

    charge_id = schema[:properties]["charge_id"]
    assert_equal "string", charge_id[:type]
    assert_equal "$.data.object.id", charge_id[:"x-dex-at"]
    assert_equal "$.data.object.receipt_email", schema[:properties]["receipt_email"][:"x-dex-at"]
  end

  def test_json_schema_offers_no_foreign_document_section
    define_stripe
    error = assert_raises(ArgumentError) do
      ChargeSucceeded.contract.to_json_schema(section: :payload)
    end
    assert_match(/normalized extracted props only/, error.message)
  end

  def test_export_maps_the_concrete_registry_only
    define_stripe
    exported = Dex::Webhook.export(format: :hash)
    names = exported.map { |h| h[:name] }
    assert_includes names, "ChargeSucceeded"
    refute_includes names, "StripeWebhook"

    schemas = Dex::Webhook.export(format: :json_schema)
    assert(schemas.any? { |s| s[:title] == "ChargeSucceeded" })
  end

  def test_export_rejects_unknown_formats
    error = assert_raises(ArgumentError) { Dex::Webhook.export(format: :yaml) }
    assert_match(/unknown format: :yaml. Known: :hash, :json_schema/, error.message)
  end
end
