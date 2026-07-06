# frozen_string_literal: true

module Dex
  class Ok
    attr_reader :value

    def initialize(value, source: nil)
      @value = value
      @source = source
    end

    def ok? = true
    def error? = false

    def value! = @value

    # Symmetric with Err#error, so uniform handling like `result.error&.code`
    # works on both branches without a NoMethodError on the success path.
    def error = nil

    def deconstruct
      [@value]
    end

    def deconstruct_keys(keys)
      return { value: @value } unless @value.respond_to?(:deconstruct_keys)
      @value.deconstruct_keys(keys)
    end

    def inspect
      label = @source ? (@source.name || @source.superclass&.name || "Anonymous") : nil
      value_str = @value.respond_to?(:inspect) ? @value.inspect : @value.to_s

      if label
        "#<Dex::Ok(#{label}) #{value_str}>"
      else
        "#<Dex::Ok #{value_str}>"
      end
    end

    alias_method :to_s, :inspect
  end
end
