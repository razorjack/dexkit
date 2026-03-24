# frozen_string_literal: true

module Dex
  class Layer
    class Transaction < Layer
      DEFERRED_CALLBACKS_KEY = :_dex_after_commit_queue

      def self.validate_adapter!(adapter)
        return if adapter.nil?

        Operation::TransactionAdapter.normalize_name(adapter)
      end

      private_class_method :validate_adapter!

      module DSL
        def transaction(enabled_or_options = nil, **options)
          validate_options!(options, %i[adapter], :transaction)

          case enabled_or_options
          when false
            set :transaction, enabled: false
          when true, nil
            Transaction.send(:validate_adapter!, options[:adapter]) if options.key?(:adapter)
            set :transaction, enabled: true, **options
          when Symbol
            Transaction.send(:validate_adapter!, enabled_or_options)
            set :transaction, enabled: true, adapter: enabled_or_options, **options
          else
            raise ArgumentError,
              "transaction expects true, false, nil, or a Symbol adapter, got: #{enabled_or_options.inspect}"
          end
        end
      end

      module InstanceMethods
        def after_commit(&block)
          raise ArgumentError, "after_commit requires a block" unless block

          deferred = Fiber[Layer::Transaction::DEFERRED_CALLBACKS_KEY]
          if deferred
            deferred << block
          else
            block.call
          end
        end
      end

      def call(ctx, &next_step)
        deferred = Fiber[DEFERRED_CALLBACKS_KEY]
        outermost = deferred.nil?
        Fiber[DEFERRED_CALLBACKS_KEY] = [] if outermost
        snapshot = Fiber[DEFERRED_CALLBACKS_KEY].length

        result, interceptor = if transaction_enabled?(ctx)
          run_adapter(ctx, snapshot) { next_step.call }
        else
          run_deferred(snapshot) { next_step.call }
        end

        flush_deferred(ctx) if outermost

        interceptor&.rethrow!
        result
      rescue # rubocop:disable Style/RescueStandardError -- explicit for clarity
        Fiber[DEFERRED_CALLBACKS_KEY]&.slice!(snapshot..)
        raise
      ensure
        Fiber[DEFERRED_CALLBACKS_KEY] = nil if outermost
      end

      private

      def run_adapter(ctx, snapshot)
        interceptor = nil
        result = transaction_execute(ctx) do
          interceptor = Dex::HaltInterceptor.new { yield }
          raise transaction_adapter(ctx).rollback_exception_class if interceptor.error?
          interceptor.result
        end

        if interceptor&.error?
          Fiber[DEFERRED_CALLBACKS_KEY]&.slice!(snapshot..)
          interceptor.rethrow!
        end

        [result, interceptor]
      end

      def run_deferred(snapshot)
        interceptor = Dex::HaltInterceptor.new { yield }

        if interceptor.error?
          Fiber[DEFERRED_CALLBACKS_KEY]&.slice!(snapshot..)
          interceptor.rethrow!
        end

        [interceptor.result, interceptor]
      end

      def transaction_enabled?(ctx)
        settings = ctx.operation.class.settings_for(:transaction)
        return false unless settings.fetch(:enabled, true)

        !transaction_adapter(ctx).nil?
      end

      def transaction_adapter(ctx)
        settings = ctx.operation.class.settings_for(:transaction)
        adapter_name = settings.fetch(:adapter, Dex.transaction_adapter)
        Operation::TransactionAdapter.for(adapter_name)
      end

      def flush_deferred(ctx)
        callbacks = Fiber[DEFERRED_CALLBACKS_KEY]
        return if callbacks.empty?

        flush = -> { callbacks.each(&:call) }
        enabled = ctx.operation.class.settings_for(:transaction).fetch(:enabled, true)
        adapter = enabled && transaction_adapter(ctx)
        if adapter
          adapter.after_commit(&flush)
        else
          flush.call
        end
      end

      def transaction_execute(ctx, &block)
        transaction_adapter(ctx).wrap(&block)
      end
    end
  end
end
