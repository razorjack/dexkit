# frozen_string_literal: true

module Dex
  class Layer
    class Callback < Layer
      def self.list(klass, type)
        parent = klass.superclass.respond_to?(:before) ? list(klass.superclass, type) : []
        parent + own(klass, type)
      end

      def self.any?(klass)
        %i[before after around].any? { |type| list(klass, type).any? }
      end

      def self.own(klass, type)
        callbacks = klass.instance_variable_get(:@_callbacks)
        callbacks ? callbacks[type] : []
      end

      def self.register(klass, type, entry)
        callbacks = klass.instance_variable_get(:@_callbacks)
        unless callbacks
          callbacks = { before: [], after: [], around: [] }
          klass.instance_variable_set(:@_callbacks, callbacks)
        end
        callbacks[type] << entry
      end

      def self.validate!(callable, block)
        return if callable.is_a?(Symbol)
        return if callable.nil? && block
        return if callable.is_a?(Proc)

        if callable.nil?
          raise ArgumentError, "callback requires a Symbol, Proc, or block"
        else
          raise ArgumentError, "callback must be a Symbol or Proc, got: #{callable.class}"
        end
      end

      private_class_method :own, :register, :validate!

      module DSL
        def before(callable = nil, &block)
          Callback.send(:validate!, callable, block)
          entry = callable.is_a?(Symbol) ? [:method, callable] : [:proc, callable || block]
          Callback.send(:register, self, :before, entry)
        end

        def after(callable = nil, &block)
          Callback.send(:validate!, callable, block)
          entry = callable.is_a?(Symbol) ? [:method, callable] : [:proc, callable || block]
          Callback.send(:register, self, :after, entry)
        end

        def around(callable = nil, &block)
          Callback.send(:validate!, callable, block)
          entry = callable.is_a?(Symbol) ? [:method, callable] : [:proc, callable || block]
          Callback.send(:register, self, :around, entry)
        end
      end

      def call(ctx, &next_step)
        return next_step.call unless Callback.any?(ctx.operation.class)

        success_halt = nil
        result = run_around(ctx, Callback.list(ctx.operation.class, :around)) do
          run_each(ctx, :before)
          interceptor = Dex::HaltInterceptor.new { next_step.call }
          if interceptor.error?
            interceptor.rethrow!
          elsif interceptor.halted?
            success_halt = interceptor
            run_each(ctx, :after)
            interceptor.result
          else
            run_each(ctx, :after)
            interceptor.result
          end
        end
        success_halt&.rethrow!
        result
      end

      private

      def invoke(ctx, cb)
        kind, callable = cb
        case kind
        when :method then ctx.operation.send(callable)
        when :proc then ctx.operation.instance_exec(&callable)
        end
      end

      def run_around(ctx, chain, &core)
        if chain.empty?
          core.call
        else
          kind, callable = chain.first
          rest = chain[1..]
          continuation = -> { run_around(ctx, rest, &core) }
          case kind
          when :method then ctx.operation.send(callable) { continuation.call }
          when :proc then ctx.operation.instance_exec(continuation, &callable)
          end
        end
      end

      def run_each(ctx, type)
        Callback.list(ctx.operation.class, type).each { |cb| invoke(ctx, cb) }
      end
    end
  end
end
