# frozen_string_literal: true

module Dex
  class Layer
    class Trace < Layer
      def call(ctx, &next_step)
        Dex::Trace.with_frame(
          type: :operation,
          id: ctx.id,
          class: ctx.operation.class.name
        ) do
          ctx.trace_id = Dex::Trace.trace_id
          next_step.call
        end
      end
    end
  end
end
