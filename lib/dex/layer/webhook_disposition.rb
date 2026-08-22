# frozen_string_literal: true

module Dex
  class Layer
    # Outermost layer of the webhook trusted execution pipeline. Catches
    # the tagged disposition channel (discard!/fail!/reply!), records the
    # disposition on the webhook instance for the receiver's fixed
    # finalization, and enforces two boundary rules the plan pins down:
    #
    # - Dex::NotAuthorized from downstream authorized operations is
    #   terminal (:unauthorized), never retried.
    # - A returned Dex::Err is rejected prescriptively - an ignored Err
    #   is a money-losing footgun, not a handled delivery.
    class WebhookDisposition < Layer
      module InstanceMethods
        def discard!(code)
          WebhookDisposition.validate_code!(self, code, bang: "discard!", dsl: "discard", kind: :discard)
          message = self.class._webhook_disposition_message(:discard, code)
          throw(:_dex_halt, Dex::Webhook::Halt.discard(code: code, message: message, webhook: self))
        end

        def fail!(code, message = nil)
          WebhookDisposition.validate_code!(self, code, bang: "fail!", dsl: "failure", kind: :failure)
          message ||= self.class._webhook_disposition_message(:failure, code)
          throw(:_dex_halt, Dex::Webhook::Halt.fail(code: code, message: message, webhook: self))
        end

        def reply!(json: nil, body: nil, content_type: nil)
          if self.class._webhook_mode == :async
            raise ArgumentError,
              "#{Layer::Result.source_label(self.class)} called reply! but is `mode :async` - " \
              "the response already went out at 202 before the worker ran. " \
              "Handshake webhooks are `mode :inline`."
          end
          if json.nil? && body.nil?
            raise ArgumentError, "reply! takes exactly one of json: or body:, but neither was given."
          end
          if !json.nil? && !body.nil?
            raise ArgumentError, "reply! takes exactly one of json: or body:, but both were given."
          end
          if !json.nil? && !content_type.nil?
            raise ArgumentError, "reply! content_type: only applies to body: - json: is always application/json."
          end
          raise ArgumentError, "reply! body: must be a String, got #{body.class}" if body && !body.is_a?(String)
          if !content_type.nil? && !(content_type.is_a?(String) && !content_type.strip.empty?)
            raise ArgumentError,
              "reply! content_type: must be a non-blank String (it becomes a Rack header " \
              "value), got #{content_type.inspect}."
          end

          reply = json.nil? ? { body: body, content_type: content_type } : { json: json }
          throw(:_dex_halt, Dex::Webhook::Halt.reply(reply: reply, webhook: self))
        end
      end

      def self.validate_code!(webhook, code, bang:, dsl:, kind:)
        unless code.is_a?(Symbol)
          raise ArgumentError,
            "#{Layer::Result.source_label(webhook.class)} called #{bang} with #{code.inspect} " \
            "(#{code.class}). Codes must be Symbols, e.g. #{bang}(:#{(kind == :discard) ? "already_processed" : "upstream_down"})."
        end

        declared = webhook.class.public_send(:"_webhook_#{kind}_codes")
        return if declared.include?(code)

        raise ArgumentError,
          "#{Layer::Result.source_label(webhook.class)} called #{bang} with undeclared code " \
          "#{code.inspect}. Declared #{dsl} codes: #{declared.inspect}. " \
          "Declare it with `#{dsl} #{code.inspect}` or use a declared code."
      end

      def call(ctx, &next_step)
        webhook = ctx.operation
        interceptor = Dex::HaltInterceptor.new { next_step.call }

        if interceptor.halted?
          halt = interceptor.halt
          unless halt.is_a?(Dex::Webhook::Halt) && halt.webhook.equal?(webhook)
            raise ArgumentError,
              "#{Layer::Result.source_label(webhook.class)} intercepted a halt that was not " \
              "thrown by this webhook's discard!/fail!/reply!. Webhooks declare a delivery's " \
              "fate only through their own disposition methods."
          end

          webhook._record_disposition(halt)
          return nil
        end

        result = interceptor.result
        if result.is_a?(Dex::Err)
          raise ArgumentError,
            "#{Layer::Result.source_label(webhook.class)}#perform returned a Dex::Err " \
            "(code #{result.error.code.inspect}) - an ignored failed result would be acked " \
            "as handled and the delivery lost. Use call! so failures propagate, or handle " \
            "the result explicitly (fail!/discard!)."
        end

        result
      rescue Dex::NotAuthorized, Dex::Authorize::ScopedRefNotFound => e
        webhook._record_unauthorized(e)
        nil
      end
    end
  end
end
