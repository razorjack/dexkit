# frozen_string_literal: true

module Dex
  class Layer
    class Rescue < Layer
      # A later rescue_from for the same exception class replaces the
      # earlier one, so a subclass can override an inherited mapping and
      # the replaced handler disappears from the catalog and explain.
      def self.handlers(klass)
        inherited_list(klass, :@_rescue_handlers).reverse.uniq { |h| h[:exception_class] }.reverse
      end

      def self.register(klass, entry)
        own_list(klass, :@_rescue_handlers) << entry.freeze
      end

      # The most specific matching handler wins, regardless of declaration
      # order. Shared by converting and Layer::WebhookRescue.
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

          best = handler if best.nil? || handler[:exception_class] < best[:exception_class]
        end
        best
      end

      # Runs the block and converts a StandardError matching a rescue_from
      # handler into that handler's Dex::Error, preserving the original
      # exception under details[:original]. Dex::Error and unmatched
      # exceptions propagate unchanged. Used by the Rescue layer and by the
      # layers above it that run user code Rescue cannot see (guard blocks,
      # lock acquisition).
      def self.converting(operation_class)
        yield
      rescue Dex::Error
        raise
      rescue => e
        handler = handler_for(operation_class, e)
        raise unless handler

        raise Dex::Error.new(handler[:code], handler[:message] || e.message, details: { original: e })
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
          unless message.nil? || message.is_a?(String)
            raise ArgumentError,
              "rescue_from message: must be a String, got: #{message.inspect}. " \
              "Omit it to use the exception's own message."
          end

          exception_classes.each do |klass|
            Rescue.send(:register, self, { exception_class: klass, code: as, message: Dex::Deep.frozen_copy(message) })
          end
        end
      end

      def call(ctx, &next_step)
        Rescue.converting(ctx.operation.class, &next_step)
      end
    end
  end
end
