# frozen_string_literal: true

module Dex
  class Layer
    class Result < Layer
      def self.success_type(klass)
        inherited_value(klass, :@_success_type)
      end

      def self.declared_errors(klass)
        inherited_list(klass, :@_declared_errors).uniq
      end

      # The declared message for a code, nearest definition winning. nil when
      # the code was declared without a message.
      def self.error_message(klass, code)
        inherited_list(klass, :@_declared_error_messages) { |h| [h] }
          .reduce({}, :merge)[code]
      end

      # Human-readable class label for error messages; anonymous classes
      # fall back to their nearest named ancestor.
      def self.source_label(klass)
        klass.name || klass.superclass&.name || "Anonymous"
      end

      module DSL
        def success(type)
          @_success_type = type
        end

        def error(*codes)
          message = codes.pop if codes.last.is_a?(String)

          invalid = codes.reject { |c| c.is_a?(Symbol) }
          if invalid.any?
            raise ArgumentError, "error codes must be Symbols, got: #{invalid.map(&:inspect).join(", ")}"
          end

          if message && codes.size != 1
            raise ArgumentError,
              "error with a message takes exactly one code, got: #{codes.map(&:inspect).join(", ")}. " \
              "Declare messages one code at a time."
          end

          @_declared_errors ||= []
          @_declared_errors.concat(codes)

          if message
            @_declared_error_messages ||= {}
            @_declared_error_messages[codes.first] = message
          end
        end
      end

      module InstanceMethods
        def error!(code, message = nil, details: nil)
          unless code.is_a?(Symbol)
            raise ArgumentError,
              "#{Result.source_label(self.class)} called error! with #{code.inspect} (#{code.class}). " \
              "Error codes must be Symbols, e.g. error!(:not_found)."
          end

          declared = Result.declared_errors(self.class)
          if declared.any? && !declared.include?(code)
            raise ArgumentError,
              "#{Result.source_label(self.class)} called error! with undeclared code #{code.inspect}. " \
              "Declared codes: #{declared.inspect}. Declare it with `error #{code.inspect}` " \
              "or use a declared code."
          end

          # Fall back to the message declared alongside the code (error :code,
          # "message"), before Dex::Error's own nil -> code.to_s fallback.
          message ||= Result.error_message(self.class, code)

          throw(:_dex_halt, Dex::Halt.new(type: :error, error_code: code, error_message: message,
            error_details: details))
        end

        def success!(value = nil, **attrs)
          if !value.nil? && !attrs.empty?
            raise ArgumentError,
              "#{Result.source_label(self.class)} called success! with both a value (#{value.inspect}) " \
              "and keyword attributes (#{attrs.inspect}). Pass one or the other."
          end

          throw(:_dex_halt, Dex::Halt.new(type: :success, value: attrs.empty? ? value : attrs))
        end
      end

      def call(ctx, &next_step)
        interceptor = Dex::HaltInterceptor.new { next_step.call }
        if interceptor.error?
          h = interceptor.halt
          raise Dex::Error.new(h.error_code, h.error_message, details: h.error_details)
        end
        validate_success_type!(ctx, interceptor.result)
        interceptor.result
      end

      private

      def validate_success_type!(ctx, value)
        success_type = Result.success_type(ctx.operation.class)
        return unless success_type
        return if success_type === value

        klass = ctx.operation.class
        if value.nil?
          raise ArgumentError,
            "#{Result.source_label(klass)} declared `success #{success_type.inspect}` but returned nil. " \
            "Return a #{success_type.inspect}, or declare `success _Nilable(#{success_type.inspect})` " \
            "if nil is a valid result."
        end

        raise ArgumentError,
          "#{Result.source_label(klass)} declared `success #{success_type.inspect}` but returned #{value.class}"
      end
    end
  end
end
