# frozen_string_literal: true

module Dex
  class Layer
    def call(ctx, &next_step)
      next_step.call
    end

    def explain(ctx)
      nil
    end
  end
end
