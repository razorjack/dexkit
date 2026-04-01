# frozen_string_literal: true

module Dex
  class Operation
    class SafeProxy
      def initialize(operation)
        @operation = operation
      end

      def call
        result = @operation.call
        Dex::Ok.new(result, source: @operation.class)
      rescue Dex::Error => e
        Dex::Err.new(e, source: @operation.class)
      end

      def async(*)
        raise NoMethodError,
          "safe and async are alternative execution strategies. " \
          "For async outcome reconstruction, use wait/wait! on the ticket."
      end
    end
  end
end
