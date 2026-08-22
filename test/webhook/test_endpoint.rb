# frozen_string_literal: true

require "test_helper"

class WebhookEndpointTest < Minitest::Test
  def define_acme
    define_webhook(:AcmeWebhook) do
      source :acme
      verify { headers["X-Acme-Token"] == "tok" }
      dedup false
      prop :units, Integer, at: "usage.units"

      def perform = nil
    end
  end

  def test_endpoint_is_a_rack_callable
    define_acme
    endpoint = AcmeWebhook.endpoint

    status, headers, body = endpoint.call(webhook_env(
      body: JSON.generate("usage" => { "units" => 12 }),
      headers: { "X-Acme-Token" => "tok" }
    ))
    assert_equal 200, status
    assert_equal({}, headers)
    assert_equal [""], body
  end

  def test_endpoint_renders_lowercase_rack_headers
    define_acme
    AcmeWebhook.respond do |_receipt, response|
      response.header "X-Custom", "yes"
    end

    _status, headers, = AcmeWebhook.endpoint.call(webhook_env(
      body: JSON.generate("usage" => { "units" => 12 }),
      headers: { "X-Acme-Token" => "tok" }
    ))
    assert_equal "yes", headers["x-custom"]
  end

  def test_endpoint_validates_at_mount_time
    define_webhook(:UnverifiedHook) do
      source :naked
      dedup false
    end

    error = assert_raises(ArgumentError) { UnverifiedHook.endpoint }
    assert_match(/declares no verify/, error.message)
  end

  def test_endpoint_rejects_non_owners_at_mount_time
    define_webhook(:Dispatcher) do
      source :acme
      verify false
      dedup false
      route { payload["type"] }
    end
    define_webhook(:Leaf, parent: Dispatcher) { on "thing.happened" }

    error = assert_raises(ArgumentError) { Leaf.endpoint }
    assert_match(/does not own an endpoint/, error.message)
  end

  # --- reload safety: the endpoint follows the constant, not a dead object ---

  def test_endpoint_re_resolves_the_class_by_name_across_a_reload
    define_acme
    endpoint = AcmeWebhook.endpoint

    # Simulate a Zeitwerk reload: the constant is replaced by a fresh
    # class object. The old object is now dead, but the mounted endpoint
    # holds only its name.
    Dex::Webhook.deregister(AcmeWebhook)
    Object.send(:remove_const, :AcmeWebhook)
    seen = false
    define_webhook(:AcmeWebhook) do
      source :acme
      verify { headers["X-Acme-Token"] == "tok" }
      dedup false
      prop :units, Integer, at: "usage.units"
      define_method(:perform) { seen = true }
    end

    status, = endpoint.call(webhook_env(
      body: JSON.generate("usage" => { "units" => 12 }),
      headers: { "X-Acme-Token" => "tok" }
    ))
    assert_equal 200, status
    assert seen, "the freshly reloaded class should have handled the delivery"
  end

  def test_endpoint_raises_when_its_constant_no_longer_resolves
    define_acme
    endpoint = AcmeWebhook.endpoint
    Dex::Webhook.deregister(AcmeWebhook)
    Object.send(:remove_const, :AcmeWebhook)

    error = assert_raises(ArgumentError) { endpoint.call(webhook_env(body: "{}")) }
    assert_match(/can no longer resolve/, error.message)
  ensure
    # Re-define so teardown's tracked cleanup has a constant to remove.
    define_webhook(:AcmeWebhook) do
      source :acme
      verify false
      dedup false
    end
  end

  # --- respond: provider-tunable rendering ---

  def test_respond_tunes_status_headers_and_body
    define_webhook(:AcmeWebhook) do
      source :acme
      verify { headers["X-Acme-Token"] == "tok" }
      dedup false
      prop :units, Integer, at: "usage.units"
      discard :already_seen

      respond do |receipt, response|
        if receipt.status == :discarded
          response.header "X-Acme-No-Retry", "1"
          response.status 204
          response.body ""
        end
      end

      def perform = discard!(:already_seen)
    end

    receipt = AcmeWebhook.receive(webhook_env(
      body: JSON.generate("usage" => { "units" => 12 }),
      headers: { "X-Acme-Token" => "tok" }
    ))
    assert_equal :discarded, receipt.status
    assert_equal 204, receipt.http_status
    assert_equal "1", receipt.response_headers["X-Acme-No-Retry"]
  end

  def test_respond_runs_for_rejections_too
    define_acme
    AcmeWebhook.respond do |receipt, response|
      response.header "X-Outcome", receipt.status.to_s
    end

    receipt = AcmeWebhook.receive(webhook_env(body: "{}"))
    assert_equal :rejected, receipt.status
    assert_equal "rejected", receipt.response_headers["X-Outcome"]
  end

  def test_a_raising_respond_block_becomes_a_loud_failure
    define_acme
    AcmeWebhook.respond do |_receipt, _response|
      raise "renderer broke"
    end

    receipt = AcmeWebhook.receive(webhook_env(
      body: JSON.generate("usage" => { "units" => 12 }),
      headers: { "X-Acme-Token" => "tok" }
    ))
    assert_equal :failed, receipt.status
    assert_equal 500, receipt.http_status
    assert_equal "renderer broke", receipt.exception.message
  end

  def test_response_setters_validate_their_arguments
    response = Dex::Webhook::Response.new(status: 200)

    error = assert_raises(ArgumentError) { response.status 99 }
    assert_match(/response status must be an Integer HTTP status/, error.message)

    error = assert_raises(ArgumentError) { response.header "", "x" }
    assert_match(/header name must be a non-blank String/, error.message)

    error = assert_raises(ArgumentError) { response.header "X-A", 1 }
    assert_match(/header value must be a String/, error.message)

    error = assert_raises(ArgumentError) { response.body 42 }
    assert_match(/response body must be a String/, error.message)
  end
end
