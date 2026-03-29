# frozen_string_literal: true

module Dex
  class Func
    class SafeProxy
      def initialize(func)
        @func = func
      end

      def call
        result = @func.call
        Dex::Ok.new(result, source: @func.class)
      rescue Dex::Error => e
        Dex::Err.new(e, source: @func.class)
      end
    end
  end
end
