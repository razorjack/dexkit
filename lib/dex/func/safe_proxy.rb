# frozen_string_literal: true

module Dex
  class Func
    class SafeProxy
      def initialize(func)
        @func = func
      end

      def call
        result = @func.call
        Dex::Ok.new(result)
      rescue Dex::Error => e
        Dex::Err.new(e)
      end
    end
  end
end
