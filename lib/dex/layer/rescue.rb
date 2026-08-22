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

      # The most specific matching handler wins, regardless of declaration
      # order. Among handlers for the same exception class, the latest
      # declaration wins (so subclasses can override inherited handlers).
      # Shared by the Rescue layer, the Guard layer (guard blocks that raise),
      # and the Transaction layer (lock acquisition that raises).
      def self.handler_for(operation_class, exception)
        # Denial can never be converted into a business error — a handler
        # for StandardError (or any ancestor) must not catch it. A scoped
        # ref that vanished from the principal's scope (revocation between
        # evaluation and lock) is a denial too, not a business outcome.
        return nil if exception.is_a?(Dex::NotAuthorized)
        return nil if exception.is_a?(Dex::Authorize::ScopedRefNotFound)

        best = nil
        handlers(operation_class).each do |handler|
          next unless exception.is_a?(handler[:exception_class])

          best = handler if best.nil? || handler[:exception_class] <= best[:exception_class]
        end
        best
      end

      # Builds (does not raise) the Dex::Error a matching handler converts an
      # exception into. The original exception is preserved under
      # details[:original].
      def self.convert(exception, handler)
        msg = handler[:message] || exception.message
        Dex::Error.new(handler[:code], msg, details: { original: exception })
      end

      private_class_method :register

      module DSL
        def rescue_from(*exception_classes, as:, message: nil)
          raise ArgumentError, "rescue_from requires at least one exception class" if exception_classes.empty?

          # The layer only rescues StandardError (bare `rescue =>`), so
          # anything outside it can never be caught. Reject it loudly rather
          # than silently registering a dead handler.
          non_standard = exception_classes.reject { |k| k.is_a?(Module) && k <= StandardError }
          if non_standard.any?
            raise ArgumentError,
              "rescue_from expects StandardError subclasses, got: #{non_standard.map(&:inspect).join(", ")}. " \
              "The rescue layer only rescues StandardError - exceptions outside it (signals, exits) " \
              "cannot be converted to business errors."
          end

          # Dex::Error is re-raised by the layer before handlers are consulted,
          # so a handler for it (or a subclass) is dead too.
          dex_errors = exception_classes.select { |k| k <= Dex::Error }
          if dex_errors.any?
            raise ArgumentError,
              "rescue_from cannot convert Dex::Error, got: #{dex_errors.map(&:inspect).join(", ")}. " \
              "Business errors are already results. Declare the code with `error` and use error! instead."
          end

          # Denial is not a business error. handler_for exempts these at
          # runtime; a handler declared for them specifically is dead code.
          denials = exception_classes.select do |k|
            k <= Dex::NotAuthorized || k <= Dex::Authorize::ScopedRefNotFound
          end
          if denials.any?
            raise ArgumentError,
              "rescue_from cannot convert #{denials.map(&:inspect).join(", ")}. Authorization " \
              "denials always propagate — handle them at the boundary (controller, Kiosk, " \
              "worker), not inside the operation."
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
        handler = Rescue.handler_for(ctx.operation.class, e)
        raise unless handler

        raise Rescue.convert(e, handler)
      end
    end
  end
end
