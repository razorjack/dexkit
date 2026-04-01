# frozen_string_literal: true

module Dex
  class Err
    attr_reader :error

    def initialize(error, source: nil)
      @error = error
      @source = source
    end

    def ok? = false
    def error? = true

    def value = nil
    def value! = raise @error

    def code = @error.code
    def message = @error.message
    def details = @error.details

    def deconstruct
      [@error]
    end

    def deconstruct_keys(keys)
      { code: @error.code, message: @error.message, details: @error.details }
    end

    def inspect
      label = @source ? (@source.name || @source.superclass&.name || "Anonymous") : nil
      parts = [":#{@error.code}"]
      parts << @error.message.inspect if @error.message != @error.code.to_s
      parts << "details: #{@error.details.inspect}" if @error.details

      base = if label
        "#<Dex::Err(#{label}) #{parts.join(" ")}>"
      else
        "#<Dex::Err #{parts.join(" ")}>"
      end

      if @source
        declared = Layer::Result.declared_errors(@source)
        base += " declared: #{declared.inspect}" if declared.any?
      end

      base
    end

    alias_method :to_s, :inspect
  end
end
