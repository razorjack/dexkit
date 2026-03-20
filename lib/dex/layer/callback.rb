# frozen_string_literal: true

module Dex
  class Layer
    class Callback < Layer
      module DSL
        def before(callable = nil, &block)
          _callback_validate!(callable, block)
          entry = callable.is_a?(Symbol) ? [:method, callable] : [:proc, callable || block]
          _callback_own(:before) << entry
        end

        def after(callable = nil, &block)
          _callback_validate!(callable, block)
          entry = callable.is_a?(Symbol) ? [:method, callable] : [:proc, callable || block]
          _callback_own(:after) << entry
        end

        def around(callable = nil, &block)
          _callback_validate!(callable, block)
          entry = callable.is_a?(Symbol) ? [:method, callable] : [:proc, callable || block]
          _callback_own(:around) << entry
        end

        def _callback_list(type)
          parent_callbacks = superclass.respond_to?(:_callback_list) ? superclass._callback_list(type) : []
          parent_callbacks + _callback_own(type)
        end

        def _callback_any?
          %i[before after around].any? { |type| _callback_list(type).any? }
        end

        private

        def _callback_validate!(callable, block)
          return if callable.is_a?(Symbol)
          return if callable.nil? && block
          return if callable.is_a?(Proc)

          if callable.nil?
            raise ArgumentError, "callback requires a Symbol, Proc, or block"
          else
            raise ArgumentError, "callback must be a Symbol or Proc, got: #{callable.class}"
          end
        end

        def _callback_own(type)
          @_callbacks ||= { before: [], after: [], around: [] }
          @_callbacks[type]
        end
      end

      def call(ctx, &next_step)
        return next_step.call unless ctx.operation.class._callback_any?

        success_halt = nil
        result = run_around(ctx, list(ctx, :around)) do
          run_each(ctx, :before)
          interceptor = Operation::HaltInterceptor.new { next_step.call }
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

      def list(ctx, type) = ctx.operation.class._callback_list(type)
      def run_each(ctx, type) = list(ctx, type).each { |cb| invoke(ctx, cb) }
    end
  end
end
