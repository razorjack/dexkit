# frozen_string_literal: true

require "test_helper"

class WebhookRequestTest < Minitest::Test
  def test_exposes_the_precise_request_surface
    request = webhook_request(
      body: %({"type":"charge.succeeded"}),
      headers: { "Stripe-Signature" => "t=1,v1=abc" },
      path: "/webhooks/stripe"
    )

    assert_equal %({"type":"charge.succeeded"}), request.raw_body
    assert_equal "t=1,v1=abc", request.headers["Stripe-Signature"]
    assert_equal "POST", request.method
    assert_equal "application/json", request.content_type
    assert_equal "https://app.example.com/webhooks/stripe", request.url
  end

  def test_headers_are_case_insensitive
    request = webhook_request(headers: { "X-GitHub-Event" => "push" })
    assert_equal "push", request.headers["x-github-event"]
    assert_equal "push", request.headers["X-GITHUB-EVENT"]
    assert request.headers.key?("X-Github-Event")
    assert_nil request.headers["X-Missing"]
  end

  def test_url_is_proxy_aware
    env = webhook_env(path: "/webhooks/twilio", query: "a=1")
    env["HTTP_X_FORWARDED_PROTO"] = "https,http"
    env["HTTP_X_FORWARDED_HOST"] = "internal.lb, public.example.com"
    env["rack.url_scheme"] = "http"

    request = Dex::Webhook::Request.from(env, owner: nil)
    assert_equal "https://public.example.com/webhooks/twilio?a=1", request.url
  end

  def test_external_url_block_replaces_the_computation
    owner = build_webhook do
      external_url { "https://fixed.example.com/hooks" }
    end
    request = webhook_request(owner: owner)
    assert_equal "https://fixed.example.com/hooks", request.url
  end

  def test_oversized_bodies_raise_before_parsing
    Dex.configure { |c| c.webhook_max_body_size = 16 }
    assert_raises(Dex::Webhook::Request::Oversized) do
      webhook_request(body: "x" * 17)
    end
  ensure
    Dex.configure { |c| c.webhook_max_body_size = 1_048_576 }
  end

  def test_content_length_is_never_trusted
    Dex.configure { |c| c.webhook_max_body_size = 16 }
    env = webhook_env(body: "x" * 17)
    env["CONTENT_LENGTH"] = "1"
    assert_raises(Dex::Webhook::Request::Oversized) do
      Dex::Webhook::Request.from(env, owner: nil)
    end
  ensure
    Dex.configure { |c| c.webhook_max_body_size = 1_048_576 }
  end

  def test_rack_input_is_rewound_for_downstream_middleware
    env = webhook_env(body: "{}")
    Dex::Webhook::Request.from(env, owner: nil)
    assert_equal "{}", env["rack.input"].read
  end

  def test_payload_parses_json_lazily_and_deep_freezes
    request = webhook_request(body: %({"data":{"id":"ch_9"}}))
    assert_equal({ "data" => { "id" => "ch_9" } }, request.payload)
    assert request.payload.frozen?
    assert request.payload["data"].frozen?
  end

  def test_unparseable_json_is_invalid_input
    request = webhook_request(body: "{nope")
    error = assert_raises(Dex::InvalidInput) { request.payload }
    assert_match(/could not parse the request body as JSON/, error.message)
    refute_match(/nope/, error.message)
  end

  def test_json_root_must_be_an_object
    request = webhook_request(body: "[1,2]")
    error = assert_raises(Dex::InvalidInput) { request.payload }
    assert_match(/document root must be an object/, error.message)
    assert_match(/parses \{ \|raw\| \.\.\. \}/, error.message)
  end

  def test_form_parsing_follows_racks_nested_param_semantics
    owner = build_webhook { parses :form }
    request = webhook_request(
      owner: owner,
      body: "MessageSid=SM123&Payment%5Bamount%5D=4999",
      content_type: "application/x-www-form-urlencoded"
    )
    assert_equal "SM123", request.payload["MessageSid"]
    assert_equal "4999", request.payload["Payment"]["amount"]
  end

  def test_custom_parsers_wrap_other_roots
    owner = build_webhook do
      parses { |raw| { "lines" => raw.split("\n") } }
    end
    request = webhook_request(owner: owner, body: "a\nb")
    assert_equal({ "lines" => ["a", "b"] }, request.payload)
  end

  def test_custom_parser_exceptions_are_invalid_input
    owner = build_webhook do
      parses { |raw| raise "boom" }
    end
    request = webhook_request(owner: owner)
    error = assert_raises(Dex::InvalidInput) { request.payload }
    assert_match(/custom parser raised RuntimeError/, error.message)
  end

  def test_custom_parser_must_return_a_hash
    owner = build_webhook do
      parses { |raw| [raw] }
    end
    request = webhook_request(owner: owner)
    error = assert_raises(ArgumentError) { request.payload }
    assert_match(/parsers must return a Hash/, error.message)
  end

  def test_secure_compare_is_available_to_verify_blocks
    request = webhook_request
    assert request.secure_compare("token", "token")
    refute request.secure_compare("token", "other")
    refute request.secure_compare("token", nil)
  end

  # --- query ---

  def test_query_parses_env_query_string
    request = Dex::Webhook::Request.from(webhook_env(query: "hub.challenge=abc&token=t"), owner: nil)
    assert_equal({ "hub.challenge" => "abc", "token" => "t" }, request.query)
  end

  def test_query_parses_a_directly_built_requests_url
    request = Dex::Webhook::Request.new(url: "https://x.test/hooks?a=1&b=2")
    assert_equal({ "a" => "1", "b" => "2" }, request.query)
  end

  def test_query_is_empty_when_there_is_none
    assert_empty Dex::Webhook::Request.from(webhook_env, owner: nil).query
    assert_empty Dex::Webhook::Request.new.query
  end

  # --- Request.from never mutates its input ---

  def test_from_sets_the_owner_on_a_first_time_ownerless_request
    original = Dex::Webhook::Request.new(raw_body: "{}")
    owner = build_webhook { parses :json }
    result = Dex::Webhook::Request.from(original, owner: owner)

    refute_same original, result
    assert_nil original.instance_variable_get(:@owner)
    assert_same owner, result.instance_variable_get(:@owner)
  end

  def test_from_returns_the_same_request_for_the_same_owner
    owner = build_webhook
    original = Dex::Webhook::Request.new(raw_body: "{}", owner: owner)
    assert_same original, Dex::Webhook::Request.from(original, owner: owner)
  end

  def test_from_dups_and_clears_the_payload_for_a_different_owner
    json_owner = build_webhook { parses :json }
    original = Dex::Webhook::Request.new(raw_body: %({"a":1}), owner: json_owner)
    assert_equal({ "a" => 1 }, original.payload)

    form_owner = build_webhook { parses :form }
    result = Dex::Webhook::Request.from(original, owner: form_owner)

    refute_same original, result
    assert_same json_owner, original.instance_variable_get(:@owner)
    # The memoized JSON payload was dropped — the new owner reparses.
    refute result.instance_variable_defined?(:@payload)
    assert_equal({ "{\"a\":1}" => nil }, result.payload)
  end
end
