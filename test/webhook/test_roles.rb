# frozen_string_literal: true

require "test_helper"

class WebhookRolesTest < Minitest::Test
  def define_stripe_dispatcher
    define_webhook(:StripeWebhook) do
      source :stripe
      verify { true }
      dedup false
      route { payload["type"] }
    end
  end

  # --- roles from local declarations ---

  def test_declaring_route_locally_makes_a_dispatcher
    define_stripe_dispatcher
    assert_equal :dispatcher, StripeWebhook._webhook_role
    assert StripeWebhook._webhook_endpoint_owner?
  end

  def test_declaring_on_locally_makes_a_concrete_webhook
    define_stripe_dispatcher
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) { on "charge.succeeded" }
    assert_equal :concrete, ChargeSucceeded._webhook_role
    refute ChargeSucceeded._webhook_endpoint_owner?
    assert_equal StripeWebhook, ChargeSucceeded._webhook_endpoint_class
  end

  def test_a_subclass_of_a_concrete_webhook_does_not_answer_for_its_parent
    define_stripe_dispatcher
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) { on "charge.succeeded" }
    define_webhook(:SpecialCharge, parent: ChargeSucceeded) {}
    assert_equal :undeclared, SpecialCharge._webhook_role
  end

  def test_a_local_verify_with_no_other_role_is_a_single_webhook_class
    define_webhook(:UsageReported) do
      source :acme
      verify { true }
      dedup false
    end
    assert_equal :concrete, UsageReported._webhook_role
    assert UsageReported._webhook_endpoint_owner?
    assert_equal UsageReported, UsageReported._webhook_endpoint_class
  end

  def test_abstract_marks_a_shared_base
    define_stripe_dispatcher
    define_webhook(:ChargeBase, parent: StripeWebhook) { abstract }
    assert_equal :abstract, ChargeBase._webhook_role
  end

  # --- registry lists concrete classes only ---

  def test_registry_excludes_dispatchers_and_abstract_bases
    define_stripe_dispatcher
    define_webhook(:ChargeBase, parent: StripeWebhook) { abstract }
    define_webhook(:ChargeSucceeded, parent: ChargeBase) { on "charge.succeeded" }
    define_webhook(:UsageReported) do
      source :acme
      verify { true }
      dedup false
    end

    registry = Dex::Webhook.registry
    assert_includes registry, ChargeSucceeded
    assert_includes registry, UsageReported
    refute_includes registry, StripeWebhook
    refute_includes registry, ChargeBase
  end

  # --- routing validation, reported when routing loads ---

  def test_routing_maps_on_values_to_classes
    define_stripe_dispatcher
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) { on "charge.succeeded" }
    define_webhook(:ChargeRefunded, parent: StripeWebhook) { on "charge.refunded", "charge.reversed" }

    table = Dex::Webhook::Routing.table_for(StripeWebhook)
    assert_equal ChargeSucceeded, table["charge.succeeded"]
    assert_equal ChargeRefunded, table["charge.refunded"]
    assert_equal ChargeRefunded, table["charge.reversed"]
  end

  def test_duplicate_on_values_under_one_dispatcher_raise_with_both_class_names
    define_stripe_dispatcher
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) { on "charge.succeeded" }
    define_webhook(:ChargeCopied, parent: StripeWebhook) { on "charge.succeeded" }

    error = assert_raises(ArgumentError) { Dex::Webhook::Routing.table_for(StripeWebhook) }
    assert_match(/routes "charge.succeeded" to both ChargeCopied and ChargeSucceeded/, error.message)
  end

  def test_a_class_under_a_dispatcher_with_neither_on_nor_abstract_is_an_error
    define_stripe_dispatcher
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) {}

    error = assert_raises(ArgumentError) { Dex::Webhook::Routing.table_for(StripeWebhook) }
    assert_match(/ChargeSucceeded sits under the StripeWebhook dispatcher/, error.message)
    assert_match(/declares neither `on` nor `abstract`/, error.message)
  end

  def test_reset_routing_revalidates_against_the_fresh_class_set
    define_stripe_dispatcher
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) { on "charge.succeeded" }
    assert_equal ChargeSucceeded, Dex::Webhook::Routing.table_for(StripeWebhook)["charge.succeeded"]

    Dex::Webhook.deregister(ChargeSucceeded)
    Object.send(:remove_const, :ChargeSucceeded)
    Dex::Webhook.reset_routing!

    assert_nil Dex::Webhook::Routing.table_for(StripeWebhook)["charge.succeeded"]
  end

  def test_a_class_declared_while_routing_builds_is_not_lost
    define_stripe_dispatcher
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) { on "charge.succeeded" }

    # Simulate an autoload landing mid-build: the first build completes
    # against the old set, then a new class declares `on` (which calls
    # reset!). Memoizing that stale table would drop the new class — and
    # under the old lock-across-build design this reset deadlocked.
    original = Dex::Webhook::Routing.method(:build_table)
    test = self
    builds = 0
    Dex::Webhook::Routing.stub(:build_table, lambda { |dispatcher|
      table = original.call(dispatcher)
      builds += 1
      if builds == 1
        test.define_webhook(:ChargeRefunded, parent: StripeWebhook) { on "charge.refunded" }
      end
      table
    }) do
      table = Dex::Webhook::Routing.table_for(StripeWebhook)
      assert_equal ChargeRefunded, table["charge.refunded"]
    end
    assert_equal 2, builds
  end

  def test_reload_reregisters_redefined_classes_under_fresh_routing
    define_stripe_dispatcher
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) { on "charge.succeeded" }
    Dex::Webhook::Routing.table_for(StripeWebhook)

    # Simulate a Zeitwerk reload: the constant is replaced by a fresh
    # class object answering to a different event.
    Dex::Webhook.deregister(ChargeSucceeded)
    Object.send(:remove_const, :ChargeSucceeded)
    define_webhook(:ChargeSucceeded, parent: StripeWebhook) { on "charge.updated" }
    Dex::Webhook.reset_routing!

    table = Dex::Webhook::Routing.table_for(StripeWebhook)
    assert_equal ChargeSucceeded, table["charge.updated"]
    assert_nil table["charge.succeeded"]
  end

  def test_a_single_webhook_class_shadowed_by_on_declarations_is_an_error
    define_webhook(:UsageWebhook) do
      source :acme
      verify { true }
      dedup false
    end
    define_webhook(:UsageSpike, parent: UsageWebhook) { on "usage.spike" }

    error = assert_raises(ArgumentError) { Dex::Webhook::Routing.validate_single!(UsageWebhook) }
    assert_match(/owns an endpoint without `route`/, error.message)
    assert_match(/UsageSpike/, error.message)
    assert_match(/declare `route` on UsageWebhook/i, error.message)
  end
end
