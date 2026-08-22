# frozen_string_literal: true

module Dex
  class Layer
    # Webhook variant of Layer::Rescue: same rescue_from DSL and matching
    # rules, but a matched exception feeds the tagged disposition channel
    # as a declared fail! disposition instead of raising Dex::Error — on
    # a webhook, a mapped exception is a declared retryable failure. An
    # unmatched exception (and any Dex::Error escaping nested call!) still
    # propagates as an unexpected failure.
    class WebhookRescue < Layer
      DSL = Layer::Rescue::DSL

      def call(ctx, &next_step)
        next_step.call
      rescue Dex::Error
        raise
      rescue => e
        handler = Layer::Rescue.handler_for(ctx.operation.class, e)
        raise unless handler

        throw(:_dex_halt, Dex::Webhook::Halt.fail(
          code: handler[:code],
          message: handler[:message] || e.message,
          webhook: ctx.operation,
          original: e
        ))
      end
    end
  end
end
