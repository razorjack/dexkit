# frozen_string_literal: true

module Dex
  class HaltInterceptor
    attr_reader :result, :halt

    def initialize
      raw = catch(:_dex_halt) { yield }
      if raw.is_a?(Halt)
        @halt = raw
        @result = raw.success? ? raw.value : nil
      else
        @halt = nil
        @result = raw
      end
    end

    def halted? = !@halt.nil?
    def success? = !error?
    def error? = @halt&.error? || false

    def rethrow!
      throw(:_dex_halt, @halt) if halted?
    end
  end
end
