# frozen_string_literal: true

module Dex
  class Layer
    class Result < Layer
      def self.success_type(klass)
        klass.instance_variable_get(:@_success_type) ||
          (klass.superclass.respond_to?(:error) ? success_type(klass.superclass) : nil)
      end

      def self.declared_errors(klass)
        parent = klass.superclass.respond_to?(:error) ? declared_errors(klass.superclass) : []
        own = klass.instance_variable_get(:@_declared_errors) || []
        (parent + own).uniq
      end

      module DSL
        def success(type)
          @_success_type = type
        end

        def error(*codes)
          invalid = codes.reject { |c| c.is_a?(Symbol) }
          if invalid.any?
            raise ArgumentError, "error codes must be Symbols, got: #{invalid.map(&:inspect).join(", ")}"
          end

          @_declared_errors ||= []
          @_declared_errors.concat(codes)
        end
      end

      module InstanceMethods
        def error!(code, message = nil, details: nil)
          declared = Result.declared_errors(self.class)
          if declared.any? && !declared.include?(code)
            raise ArgumentError, "Undeclared error code: #{code.inspect}. Declared: #{declared.inspect}"
          end

          throw(:_dex_halt, Dex::Halt.new(type: :error, error_code: code, error_message: message,
            error_details: details))
        end

        def success!(value = nil, **attrs)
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
        return if value.nil?

        success_type = Result.success_type(ctx.operation.class)
        return unless success_type
        return if success_type === value

        klass = ctx.operation.class
        raise ArgumentError,
          "#{klass.name || klass.superclass.name} declared `success #{success_type.inspect}` but returned #{value.class}"
      end
    end
  end
end
