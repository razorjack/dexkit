# frozen_string_literal: true

module Dex
  class Webhook
    # The Rack-callable a webhook class mounts in routes:
    #
    #   post "webhooks/stripe", to: StripeWebhook.endpoint
    #
    # Endpoint requirements (verify stance, dedup stance, source) are
    # validated when the endpoint is built - mount time, not first
    # delivery.
    #
    # Routes are drawn once at boot and not redrawn on code reload, so the
    # endpoint stores the class NAME and re-resolves the constant on every
    # call. After a Zeitwerk reload the constant points at a fresh class
    # object; resolving by name follows it, instead of pinning the dead
    # one the registry has already pruned (which would answer every
    # delivery :unmatched until a server restart). Anonymous classes (the
    # test suite) have no name, so the captured object is used directly.
    class Endpoint
      def initialize(webhook_class)
        webhook_class._webhook_validate_endpoint!
        @webhook_class = webhook_class
        @class_name = webhook_class.name
        freeze
      end

      def call(env)
        receipt = resolve.receive(env)
        [
          receipt.http_status,
          receipt.response_headers.transform_keys(&:downcase),
          [receipt.response_body]
        ]
      end

      private

      def resolve
        return @webhook_class unless @class_name

        klass = begin
          Object.const_get(@class_name)
        rescue NameError
          raise ArgumentError,
            "Webhook endpoint for #{@class_name} can no longer resolve that constant - a " \
            "deploy or reload removed or renamed the class while its route stayed mounted. " \
            "Redraw routes or restore the class."
        end

        unless klass.is_a?(Class) && klass < Dex::Webhook
          raise ArgumentError,
            "Webhook endpoint for #{@class_name} resolved to #{klass.inspect}, which is not a " \
            "Dex::Webhook subclass. A constant collision or reload replaced the webhook class."
        end

        klass
      end
    end
  end
end
