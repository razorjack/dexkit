# frozen_string_literal: true

module Dex
  # Context DSL for Operation and Event (Literal::Properties-backed).
  #
  # Maps declared props to ambient context keys so they can be auto-filled
  # from Dex.context when not passed explicitly as kwargs.
  module ContextSetup
    extend Dex::Concern

    module ClassMethods
      include ContextDSL

      def new(**kwargs)
        _inject_ambient_context(kwargs)
        super
      end
    end
  end
end
