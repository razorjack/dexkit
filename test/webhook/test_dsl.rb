# frozen_string_literal: true

require "test_helper"

class WebhookDslTest < Minitest::Test
  # --- source ---

  def test_source_declares_the_provider
    webhook = build_webhook { source :stripe }
    assert_equal :stripe, webhook._webhook_source
  end

  def test_source_is_inherited
    base = build_webhook { source :stripe }
    assert_equal :stripe, Class.new(base)._webhook_source
  end

  def test_source_rejects_non_symbols
    error = assert_raises(ArgumentError) { build_webhook { source "stripe" } }
    assert_match(/source must be a Symbol/, error.message)
    assert_match(/"stripe"/, error.message)
  end

  # --- verify ---

  def test_verify_accepts_a_block
    webhook = build_webhook { verify { true } }
    assert_equal :block, webhook._webhook_verify[:kind]
  end

  def test_verify_accepts_a_callable
    verifier = ->(request) { true }
    webhook = build_webhook { verify verifier }
    assert_equal :callable, webhook._webhook_verify[:kind]
    assert_same verifier, webhook._webhook_verify[:callable]
  end

  def test_verify_false_opts_out_explicitly
    webhook = build_webhook { verify false }
    assert_equal :disabled, webhook._webhook_verify[:kind]
  end

  def test_verify_rejects_true
    error = assert_raises(ArgumentError) { build_webhook { verify true } }
    assert_match(/verify takes a block/, error.message)
    assert_match(/`verify false` to opt out/, error.message)
  end

  def test_verify_rejects_block_plus_callable
    error = assert_raises(ArgumentError) do
      build_webhook { verify(->(_r) { true }) { true } }
    end
    assert_match(/not both/, error.message)
  end

  def test_leaf_verify_overrides_a_plain_base
    base = build_webhook { verify { false } }
    leaf_block = -> { true }
    leaf = Class.new(base) { verify(&leaf_block) }
    assert_same leaf_block, leaf._webhook_verify[:block]
  end

  def test_verify_under_a_dispatcher_is_rejected
    define_webhook(:StripeWebhook) do
      source :stripe
      verify { true }
      dedup false
      route { payload["type"] }
    end

    error = assert_raises(ArgumentError) do
      Class.new(StripeWebhook) do
        on "charge.succeeded"
        verify { true }
      end
    end
    assert_match(/declares `verify` under the StripeWebhook dispatcher/, error.message)
    assert_match(/before routing/, error.message)
  end

  def test_route_is_rejected_when_a_descendant_already_declares_verify
    define_webhook(:StripeWebhook) { source :stripe }
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) do
      on "charge.succeeded"
      verify { true }
    end

    error = assert_raises(ArgumentError) do
      StripeWebhook.route { payload["type"] }
    end
    assert_match(/ChargeSucceeded/, error.message)
    assert_match(/could never run/, error.message)
  end

  # --- parses ---

  def test_parses_defaults_to_json
    assert_equal :json, build_webhook._webhook_parser[:kind]
  end

  def test_parses_accepts_form_and_custom_blocks
    assert_equal :form, build_webhook { parses :form }._webhook_parser[:kind]
    custom = build_webhook { parses { |raw| { "wrapped" => raw } } }
    assert_equal :custom, custom._webhook_parser[:kind]
  end

  def test_parses_rejects_unknown_formats
    error = assert_raises(ArgumentError) { build_webhook { parses :xml } }
    assert_match(/parses expects :json, :form, or a block/, error.message)
    assert_match(/:xml/, error.message)
  end

  def test_parses_rejects_format_plus_block
    error = assert_raises(ArgumentError) { build_webhook { parses(:json) { |raw| {} } } }
    assert_match(/not both/, error.message)
  end

  # --- route and on ---

  def test_route_requires_a_block
    error = assert_raises(ArgumentError) { build_webhook { route } }
    assert_match(/route requires a block/, error.message)
  end

  def test_on_accumulates_multiple_values
    webhook = build_webhook do
      on "charge.succeeded"
      on "charge.captured", "charge.updated"
    end
    assert_equal ["charge.succeeded", "charge.captured", "charge.updated"], webhook._webhook_on_values
  end

  def test_on_rejects_blank_and_non_string_values
    error = assert_raises(ArgumentError) { build_webhook { on :charge } }
    assert_match(/on values must be non-blank Strings/, error.message)

    error = assert_raises(ArgumentError) { build_webhook { on "" } }
    assert_match(/on values must be non-blank Strings/, error.message)
  end

  def test_on_requires_at_least_one_value
    error = assert_raises(ArgumentError) { build_webhook { on } }
    assert_match(/at least one discriminator value/, error.message)
  end

  def test_route_and_on_conflict_both_directions
    error = assert_raises(ArgumentError) do
      build_webhook do
        route { payload["type"] }
        on "charge.succeeded"
      end
    end
    assert_match(/declares both `route` and `on`/, error.message)

    error = assert_raises(ArgumentError) do
      build_webhook do
        on "charge.succeeded"
        route { payload["type"] }
      end
    end
    assert_match(/declares both `on` and `route`/, error.message)
  end

  def test_on_is_not_inherited
    base = build_webhook { on "charge.succeeded" }
    assert_empty Class.new(base)._webhook_on_values
  end

  def test_nested_dispatchers_are_rejected
    dispatcher = build_webhook { route { payload["type"] } }
    error = assert_raises(ArgumentError) do
      Class.new(dispatcher) { route { payload["kind"] } }
    end
    assert_match(/Nested dispatchers are not supported/, error.message)
  end

  # --- abstract ---

  def test_abstract_conflicts_with_on_and_route
    error = assert_raises(ArgumentError) do
      build_webhook do
        on "charge.succeeded"
        abstract
      end
    end
    assert_match(/declares `abstract` alongside `on`\/`route`/, error.message)

    error = assert_raises(ArgumentError) do
      build_webhook do
        abstract
        on "charge.succeeded"
      end
    end
    assert_match(/declares both `abstract` and `on`/, error.message)

    error = assert_raises(ArgumentError) do
      build_webhook do
        abstract
        route { payload["type"] }
      end
    end
    assert_match(/declares both `abstract` and `route`/, error.message)
  end

  # --- dedup ---

  def test_dedup_accepts_a_block_or_false
    webhook = build_webhook { dedup { payload["id"] } }
    assert_equal :block, webhook._webhook_dedup[:kind]

    webhook = build_webhook { dedup false }
    assert_equal :disabled, webhook._webhook_dedup[:kind]
  end

  def test_dedup_rejects_everything_else
    error = assert_raises(ArgumentError) { build_webhook { dedup true } }
    assert_match(/dedup takes a block returning the provider's delivery id/, error.message)
    assert_match(/`dedup false` to opt out/, error.message)
  end

  # --- actor ---

  def test_actor_requires_a_block
    error = assert_raises(ArgumentError) { build_webhook { actor } }
    assert_match(/actor requires a block/, error.message)
  end

  def test_async_custom_actor_without_principal_loader_raises_at_declaration
    error = assert_raises(ArgumentError) do
      build_webhook do
        mode :async
        actor { { type: :tenant, id: "t_1" } }
      end
    end
    assert_match(/custom `actor` with `mode :async`/, error.message)
    assert_match(/principal_loader/, error.message)
  ensure
    Dex.configure { |c| c.principal_loader = nil }
  end

  def test_async_custom_actor_with_principal_loader_is_accepted
    Dex.configure { |c| c.principal_loader = ->(descriptor) {} }
    webhook = build_webhook do
      mode :async
      actor { { type: :tenant, id: "t_1" } }
    end
    assert webhook._webhook_actor
  ensure
    Dex.configure { |c| c.principal_loader = nil }
  end

  # --- discard and error ---

  def test_discard_and_failure_declare_codes_with_messages
    webhook = build_webhook do
      discard :unknown_order, "No order references this charge"
      failure :payments_degraded
    end
    assert_equal [:unknown_order], webhook._webhook_discard_codes
    assert_equal [:payments_degraded], webhook._webhook_failure_codes
    assert_equal "No order references this charge",
      webhook._webhook_disposition_message(:discard, :unknown_order)
    assert_nil webhook._webhook_disposition_message(:failure, :payments_degraded)
  end

  def test_disposition_codes_are_inherited_and_deduplicated
    base = build_webhook { discard :stale }
    leaf = Class.new(base) do
      discard :stale, "Seen it"
      discard :unknown_order
    end
    assert_equal [:stale, :unknown_order], leaf._webhook_discard_codes
    assert_equal "Seen it", leaf._webhook_disposition_message(:discard, :stale)
  end

  def test_discard_rejects_non_symbol_codes
    error = assert_raises(ArgumentError) { build_webhook { discard "nope" } }
    assert_match(/discard requires at least one code/, error.message)

    error = assert_raises(ArgumentError) { build_webhook { discard 123 } }
    assert_match(/discard codes must be Symbols/, error.message)
  end

  def test_failure_with_message_takes_exactly_one_code
    raised = assert_raises(ArgumentError) do
      build_webhook { failure :a, :b, "one message" }
    end
    assert_match(/failure with a message takes exactly one code/, raised.message)
  end

  # --- persist_headers ---

  def test_persist_headers_unions_across_the_hierarchy
    base = build_webhook { persist_headers "X-GitHub-Delivery" }
    leaf = Class.new(base) { persist_headers "X-GitHub-Event", "X-GitHub-Delivery" }
    assert_equal ["X-GitHub-Delivery", "X-GitHub-Event"], leaf._webhook_persist_headers
  end

  def test_persist_headers_rejects_blank_names
    error = assert_raises(ArgumentError) { build_webhook { persist_headers "" } }
    assert_match(/non-blank String header names/, error.message)

    error = assert_raises(ArgumentError) { build_webhook { persist_headers } }
    assert_match(/at least one header name/, error.message)
  end

  # --- unmatched ---

  def test_unmatched_defaults_to_ignore_and_accepts_error
    assert_equal :ignore, build_webhook._webhook_unmatched
    assert_equal :error, build_webhook { unmatched :error }._webhook_unmatched
  end

  def test_unmatched_rejects_unknown_policies
    error = assert_raises(ArgumentError) { build_webhook { unmatched :raise } }
    assert_match(/unmatched expects :ignore/, error.message)
    assert_match(/:raise/, error.message)
  end

  # --- mode, queue, retries ---

  def test_mode_defaults_to_inline
    assert_equal :inline, build_webhook._webhook_mode
  end

  def test_mode_async_with_queue
    webhook = build_webhook { mode :async, queue: "webhooks" }
    assert_equal :async, webhook._webhook_mode
    assert_equal "webhooks", webhook._webhook_queue
  end

  def test_mode_rejects_unknown_modes
    error = assert_raises(ArgumentError) { build_webhook { mode :later } }
    assert_match(/mode must be one of \[:inline, :async\]/, error.message)
  end

  def test_queue_falls_back_to_the_global_configuration
    Dex.configure { |c| c.webhook_queue = "global-webhooks" }
    assert_equal "global-webhooks", build_webhook._webhook_queue
  ensure
    Dex.configure { |c| c.webhook_queue = nil }
  end

  def test_queue_rejects_blank_names
    error = assert_raises(ArgumentError) { build_webhook { queue "" } }
    assert_match(/queue expects a non-blank String or Symbol/, error.message)
  end

  def test_retries_requires_async_mode
    error = assert_raises(ArgumentError) do
      build_webhook do
        mode :inline
        retries 3
      end
    end
    assert_match(/`retries` applies only to async webhooks/, error.message)

    error = assert_raises(ArgumentError) do
      build_webhook do
        retries 3
        mode :inline
      end
    end
    assert_match(/`retries` applies only to async webhooks/, error.message)
  end

  def test_retries_validates_count_and_wait
    error = assert_raises(ArgumentError) { build_webhook { retries 0 } }
    assert_match(/retries count must be a positive Integer/, error.message)

    error = assert_raises(ArgumentError) { build_webhook { retries 3, wait: "soon" } }
    assert_match(/wait: must be Numeric or Proc/, error.message)
  end

  def test_retry_config_is_nil_when_the_effective_mode_is_inline
    base = build_webhook { retries 3 }
    assert_nil base._webhook_retry_config

    async = build_webhook do
      mode :async
      retries 3, wait: 10
    end
    assert_equal({ count: 3, wait: 10 }, async._webhook_retry_config)
  end

  # --- respond and external_url ---

  def test_respond_and_external_url_require_blocks
    error = assert_raises(ArgumentError) { build_webhook { respond } }
    assert_match(/respond requires a block/, error.message)

    error = assert_raises(ArgumentError) { build_webhook { external_url } }
    assert_match(/external_url requires a block/, error.message)
  end

  # --- envelope DSL is dead on a routed leaf ---

  def define_dispatcher_for_envelope
    define_webhook(:StripeWebhook) do
      source :stripe
      verify false
      dedup false
      route { payload["type"] }
    end
  end

  ENVELOPE_LEAF_DECLARATIONS = {
    source: -> { source :other },
    parses: -> { parses :form },
    dedup: -> { dedup false },
    unmatched: -> { unmatched :error },
    external_url: -> { external_url { "https://x.test" } }
  }.freeze

  def test_envelope_dsls_are_rejected_on_a_leaf_under_a_dispatcher
    ENVELOPE_LEAF_DECLARATIONS.each do |dsl, decl|
      define_dispatcher_for_envelope
      error = assert_raises(ArgumentError, "expected `#{dsl}` to be rejected") do
        Class.new(StripeWebhook) do
          on "charge.succeeded"
          instance_exec(&decl)
        end
      end
      assert_match(/declares `#{dsl}` under the StripeWebhook dispatcher/, error.message)
      assert_match(/before routing/, error.message)
    ensure
      teardown
      setup
    end
  end

  def test_route_rejects_a_descendant_that_already_declared_an_envelope_dsl
    ENVELOPE_LEAF_DECLARATIONS.each do |dsl, decl|
      define_webhook(:StripeWebhook) { source :stripe }
      leaf = Class.new(StripeWebhook) do
        on "charge.succeeded"
        instance_exec(&decl)
      end
      _track_constant(:webhook, :EnvLeaf, leaf)

      error = assert_raises(ArgumentError, "expected route to reject a leaf with `#{dsl}`") do
        StripeWebhook.route { payload["type"] }
      end
      assert_match(/could never run/, error.message)
      assert_match(/`#{dsl}`/, error.message)
    ensure
      teardown
      setup
    end
  end

  def test_an_abstract_base_above_a_dispatcher_may_own_the_envelope
    base = build_webhook do
      abstract
      source :stripe
      verify false
      parses :form
      dedup false
    end
    dispatcher = Class.new(base) { route { payload["type"] } }

    assert_equal :stripe, dispatcher._webhook_source
    assert_equal :form, dispatcher._webhook_parser[:kind]
    assert_equal :dispatcher, dispatcher._webhook_role
  end

  # --- guarded methods ---

  def test_webhooks_must_not_define_call
    error = assert_raises(ArgumentError) do
      build_webhook do
        def call = nil
      end
    end
    assert_match(/must not define #call — define #perform instead/, error.message)
  end
end
