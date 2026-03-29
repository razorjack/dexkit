# frozen_string_literal: true

module Dex
  class Operation
    class Ok
      attr_reader :value

      def initialize(value, source: nil)
        @value = value
        @source = source
      end

      def ok? = true
      def error? = false

      def value! = @value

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

    class SafeProxy
      def initialize(operation)
        @operation = operation
      end

      def call
        result = @operation.call
        Operation::Ok.new(result, source: @operation.class)
      rescue Dex::Error => e
        Operation::Err.new(e, source: @operation.class)
      end

      def async(*)
        raise NoMethodError,
          "safe and async are alternative execution strategies. " \
          "For async outcome reconstruction, use wait/wait! on the ticket."
      end
    end
  end
end
