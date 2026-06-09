# frozen_string_literal: true

module Dex
  class Layer
    class Rescue < Layer
      def self.handlers(klass)
        inherited_list(klass, :@_rescue_handlers)
      end

      def self.register(klass, entry)
        list = klass.instance_variable_get(:@_rescue_handlers)
        unless list
          list = []
          klass.instance_variable_set(:@_rescue_handlers, list)
        end
        list << entry
      end

      private_class_method :register

      module DSL
        def rescue_from(*exception_classes, as:, message: nil)
          raise ArgumentError, "rescue_from requires at least one exception class" if exception_classes.empty?

          invalid = exception_classes.reject { |k| k.is_a?(Module) && k <= Exception }
          if invalid.any?
            raise ArgumentError,
              "rescue_from expects Exception subclasses, got: #{invalid.map(&:inspect).join(", ")}"
          end

          raise ArgumentError, "rescue_from :as must be a Symbol, got: #{as.inspect}" unless as.is_a?(Symbol)

          exception_classes.each do |klass|
            Rescue.send(:register, self, { exception_class: klass, code: as, message: message })
          end
        end
      end

      def call(ctx, &next_step)
        next_step.call
      rescue Dex::Error
        raise
      rescue => e
        handler = find_handler(ctx, e)
        raise unless handler

        convert!(e, handler)
      end

      private

      # The most specific matching handler wins, regardless of declaration
      # order. Among handlers for the same exception class, the latest
      # declaration wins (so subclasses can override inherited handlers).
      def find_handler(ctx, exception)
        best = nil
        Rescue.handlers(ctx.operation.class).each do |handler|
          next unless exception.is_a?(handler[:exception_class])

          best = handler if best.nil? || handler[:exception_class] <= best[:exception_class]
        end
        best
      end

      def convert!(exception, handler)
        msg = handler[:message] || exception.message
        raise Dex::Error.new(handler[:code], msg, details: { original: exception })
      end
    end
  end
end
