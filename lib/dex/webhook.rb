# frozen_string_literal: true

require_relative "webhook/halt"
require_relative "webhook/request"
require_relative "webhook/extraction"
require_relative "webhook/routing"
require_relative "webhook/receipt"
require_relative "webhook/response"
require_relative "webhook/snapshot"
require_relative "webhook/store"
require_relative "webhook/delivery"
require_relative "webhook/receiver"
require_relative "webhook/endpoint"
require_relative "webhook/contract"
require_relative "webhook/job"
require_relative "webhook/dsl"
require_relative "webhook/roles"
require_relative "layer/webhook_disposition"
require_relative "layer/webhook_rescue"

module Dex
  # The inbound machine boundary: verified, parsed, routed, deduplicated,
  # typed translation of foreign webhook deliveries. The endpoint owner
  # (a dispatcher or single-webhook class) declares envelope mechanics
  # resolved before routing (source/verify/parses/route/dedup/unmatched/
  # external_url); the matched target declares its event (on, props,
  # dispositions, actor, mode, queue, retries, respond, perform). actor
  # resolves from the target, so a routed leaf can override it.
  class Webhook
    RESERVED_PROP_NAMES = %i[
      call call! perform meta initialize props_to_h after_commit
      payload metadata principal actor
    ].to_set.freeze

    # Envelope DSLs the endpoint owner resolves before routing. Declaring
    # any of them on a class under a dispatcher is dead — the receiver
    # reads them from the owner, never the routed leaf.
    ENVELOPE_OWNER_DSLS = {
      source: :@_webhook_source,
      verify: :@_webhook_verify,
      parses: :@_webhook_parser,
      dedup: :@_webhook_dedup,
      unmatched: :@_webhook_unmatched,
      external_url: :@_webhook_external_url
    }.freeze

    Metadata = Data.define(:delivery_id, :execution_id, :received_at, :headers)

    include Executable
    include PropsSetup
    include TypeCoercion

    extend Registry
    extend Registry::Export

    class << self
      alias_method :_registered_webhook_classes, :registry
      private :_registered_webhook_classes
    end

    # Only concrete webhook classes — dispatchers and abstract bases are
    # excluded by explicit role filtering, not by hoping the registry
    # knows about roles.
    def self.registry
      _registered_webhook_classes.select { |k| k._webhook_role == :concrete }.to_set.freeze
    end

    # call_serialized/call_serialized! come with TypeCoercion but make no
    # sense on a webhook — deliveries enter through receive.
    private_class_method :call_serialized, :call_serialized!

    extend DSL
    extend Roles

    # === Trusted execution pipeline =====================================

    use Layer::WebhookDisposition, as: :disposition
    use Layer::Transaction
    use Layer::WebhookRescue, as: :rescue
    use Layer::Callback

    # The canonical perform delegates to operations that own their own
    # transactions — Handler's default, not Operation's.
    transaction false

    def self._emits_operation_lifecycle?
      false
    end

    private :call
    private :call!

    def self.method_added(method_name)
      super

      if method_name == :call || method_name == :call!
        raise ArgumentError,
          "#{name || "Webhook"} must not define ##{method_name} — define #perform instead"
      end

      private :perform if method_name == :perform
    end

    # === Instance surface ===============================================

    # The parsed payload and delivery metadata are the escape hatch;
    # props are the API.
    attr_reader :payload, :metadata

    def perform
      raise NotImplementedError, "#{self.class.name} must implement #perform"
    end
    private :perform

    def principal
      Dex.principal
    end
    private :principal

    def actor
      Dex.actor
    end
    private :actor

    # Disposition recording — written by Layer::WebhookDisposition, read by the
    # receiver's fixed finalization.
    def _record_disposition(halt)
      @_webhook_disposition = halt
    end

    def _record_unauthorized(exception)
      @_webhook_unauthorized = exception
    end

    def _webhook_disposition
      defined?(@_webhook_disposition) ? @_webhook_disposition : nil
    end

    def _webhook_unauthorized
      defined?(@_webhook_unauthorized) ? @_webhook_unauthorized : nil
    end

    private

    def _id_prefix = "wh_"
  end
end
