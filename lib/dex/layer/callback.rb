# frozen_string_literal: true

module Dex
  class Layer
    class Callback < Layer
      def self.list(klass, type)
        inherited_list(klass, :@_callbacks).filter_map { |t, entry| entry if t == type }
      end

      def self.any?(klass)
        inherited_list(klass, :@_callbacks).any?
      end

      def self.declare(klass, type, callable, block)
        validate!(callable, block)
        entry = (callable.is_a?(Symbol) ? [:method, callable] : [:proc, callable || block]).freeze
        own_list(klass, :@_callbacks) << [type, entry].freeze
      end

      def self.validate!(callable, block)
        if callable && block
          raise ArgumentError,
            "callback takes a Symbol, a Proc, or a block, not both a #{callable.class} and a block. " \
            "Pass one, e.g. `before :load_order` or `before { load_order }`."
        end
        return if callable.is_a?(Symbol)
        return if callable.nil? && block
        return if callable.is_a?(Proc)

        if callable.nil?
          raise ArgumentError, "callback requires a Symbol, Proc, or block"
        else
          raise ArgumentError, "callback must be a Symbol or Proc, got: #{callable.class}"
        end
      end

      private_class_method :declare, :validate!

      module DSL
        def before(callable = nil, &block)
          Callback.send(:declare, self, :before, callable, block)
        end

        def after(callable = nil, &block)
          Callback.send(:declare, self, :after, callable, block)
        end

        def around(callable = nil, &block)
          Callback.send(:declare, self, :around, callable, block)
        end
      end

      def call(ctx, &next_step)
        return next_step.call unless Callback.any?(ctx.operation.class)

        # The operation's result is the core's result — whatever the around
        # callbacks return is ignored. An around that never yields skips the
        # core entirely and the operation returns nil.
        core_result = nil
        success_halt = nil
        run_around(ctx, Callback.list(ctx.operation.class, :around)) do
          run_each(ctx, :before)
          interceptor = Dex::HaltInterceptor.new { next_step.call }
          interceptor.rethrow! if interceptor.error?
          success_halt = interceptor if interceptor.halted?
          run_each(ctx, :after)
          core_result = interceptor.result
        end
        # A success! halt is re-thrown only after the around chain completes
        # normally, so around callbacks still see their post-yield code run.
        success_halt&.rethrow!
        core_result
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
