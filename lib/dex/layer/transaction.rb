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
        locked_refs = locked_ref_props(ctx.operation.class)
        if locked_refs.any? && !transaction_enabled?(ctx)
          raise ArgumentError,
            "#{Layer::Result.source_label(ctx.operation.class)} declares _Ref(..., lock: true) " \
            "props but transactions are disabled - row locks require a transaction. " \
            "Enable the transaction or drop lock: true."
        end

        outermost = Fiber[DEFERRED_CALLBACKS_KEY].nil?
        Fiber[DEFERRED_CALLBACKS_KEY] = [] if outermost
        snapshot = Fiber[DEFERRED_CALLBACKS_KEY].length

        interceptor = if transaction_enabled?(ctx)
          run_in_transaction(ctx, locked_refs) { next_step.call }
        else
          Dex::HaltInterceptor.new { next_step.call }
        end

        if interceptor.error?
          discard_deferred_after(snapshot)
          interceptor.rethrow!
        end

        flush_deferred(ctx) if outermost
        interceptor.rethrow!
        interceptor.result
      rescue # rubocop:disable Style/RescueStandardError -- explicit for clarity
        discard_deferred_after(snapshot)
        raise
      ensure
        Fiber[DEFERRED_CALLBACKS_KEY] = nil if outermost
      end

      private

      # Runs next_step inside a DB transaction, intercepting halts so an
      # error! can roll the transaction back (via the adapter's rollback
      # exception, which the adapter swallows) before the halt continues
      # up the pipeline. Returns the interceptor; the halt's value and
      # type drive what `call` does next.
      def run_in_transaction(ctx, locked_refs)
        adapter = transaction_adapter(ctx)
        interceptor = nil
        adapter.wrap do
          acquire_ref_locks_with_rescue(ctx, locked_refs) unless locked_refs.empty?
          interceptor = Dex::HaltInterceptor.new { yield }
          raise adapter.rollback_exception_class if interceptor.error?

          interceptor.result
        end
        interceptor
      end

      # Locks every lock-flagged _Ref record in prop-declaration order. A
      # deterministic order minimizes deadlock risk when concurrent
      # operations lock overlapping rows. lock! also reloads, so perform
      # sees fresh data under the lock. Instances passed directly by the
      # caller are re-locked too.
      # lock! can raise (e.g. ActiveRecord::RecordNotFound if the row vanished
      # between find and lock). A matching rescue_from converts it before it
      # leaves the transaction layer, rolling the transaction back. Rescue
      # sits below Transaction in the pipeline, so it never sees these
      # otherwise.
      def acquire_ref_locks_with_rescue(ctx, locked_refs)
        acquire_ref_locks(ctx, locked_refs)
      rescue Dex::Error
        raise
      rescue => e
        handler = Layer::Rescue.handler_for(ctx.operation.class, e)
        raise unless handler

        raise Layer::Rescue.convert(e, handler)
      end

      def acquire_ref_locks(ctx, locked_refs)
        operation = ctx.operation
        rechecked_props = []
        locked_refs.each do |prop, descriptor|
          if descriptor[:ref].scope
            reacquire_scoped_locked_ref(operation, prop, descriptor)
            rechecked_props << prop.name
          else
            value = operation.public_send(prop.name)
            next if value.nil?

            if descriptor[:array]
              Array(value).each { |record| record&.lock! }
            else
              value.lock!
            end
          end
        end

        # Record checks re-run under the lock — this can only tighten: it
        # may deny after the initial evaluation passed, never authorize.
        unless rechecked_props.empty?
          Dex::Authorize::Evaluator.recheck_records!(operation, props: rechecked_props,
            phase: :execute, execution_id: ctx.id)
        end
      end

      # Scoped locked refs are reacquired inside the open transaction via
      # a fresh scope request: an intersect-scoped relation with the lock
      # applied, found by the recorded source IDs. The prop value is
      # replaced with the freshly locked record — never merely verified.
      # A miss here (revocation between evaluation and lock) raises
      # ScopedRefNotFound and rolls the transaction back.
      def reacquire_scoped_locked_ref(operation, prop, descriptor)
        Dex::Authorize::RefResolver.relock!(operation, prop, array: descriptor[:array])
      end

      # [prop, descriptor] pairs for every lock-flagged _Ref prop, in
      # declaration order. Event::Handler also uses this layer and has no
      # props.
      def locked_ref_props(operation_class)
        return [] unless operation_class.respond_to?(:literal_properties)

        operation_class.literal_properties.filter_map do |prop|
          descriptor = lock_ref_in(prop.type)
          [prop, descriptor] if descriptor
        end
      end

      # Returns { array: bool, ref: RefType } when the type carries a
      # lock-flagged RefType, unwrapping Nilable and Array wrappers; nil
      # otherwise.
      def lock_ref_in(type, array: false)
        return { array: array, ref: type } if type.is_a?(Dex::RefType) && type.lock

        case type
        when Literal::Types::NilableType then lock_ref_in(type.type, array: array)
        when Literal::Types::ArrayType then lock_ref_in(type.type, array: true)
        end
      end

      # Runs every callback even if one raises: after_commit side effects
      # (emails, webhooks) are independent, so a failure in one must not skip
      # the rest. Extra failures are warned; the first is re-raised so the
      # caller still sees a failure.
      def run_after_commit_callbacks(callbacks, ctx)
        errors = []
        callbacks.each do |callback|
          run_after_commit_callback(callback, ctx)
        rescue => e
          errors << e
        end
        return if errors.empty?

        errors.drop(1).each { |e| Dex.warn("after_commit callback raised: #{e.message}") }
        raise errors.first
      end

      # after_commit callbacks run after the transaction has committed, so an
      # error!/success! halt inside one can no longer change the outcome. The
      # halt would otherwise escape the flush loop and be misread as a
      # business error, silently reporting a failure on already-committed work.
      def run_after_commit_callback(callback, ctx)
        interceptor = Dex::HaltInterceptor.new { callback.call }
        return unless interceptor.halted?

        raise ArgumentError,
          "#{Layer::Result.source_label(ctx.operation.class)} called error!/success! from an " \
          "after_commit callback - the transaction has already committed, so the operation's " \
          "outcome can no longer change. Raise an exception or handle the failure inside the callback."
      end

      def discard_deferred_after(snapshot)
        Fiber[DEFERRED_CALLBACKS_KEY]&.slice!(snapshot..)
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

      # Deferred callbacks fire at the outermost real commit, even when this
      # operation's own transaction is disabled. Keying off reality (an open
      # ambient transaction) rather than the op's setting means a
      # `transaction false` op run inside a user-opened transaction still
      # drops its after_commit callbacks on rollback.
      #
      #   adapter nil                     -> flush now (Mongoid-only apps)
      #   transaction enabled             -> adapter.after_commit (raises
      #                                      LoadError on Rails < 7.2)
      #   transaction disabled, supported -> adapter.after_commit (defers to
      #                                      the ambient commit if any)
      #   transaction disabled, older Rails -> flush now
      def flush_deferred(ctx)
        callbacks = Fiber[DEFERRED_CALLBACKS_KEY]
        return if callbacks.empty?

        flush = -> { run_after_commit_callbacks(callbacks, ctx) }
        adapter = transaction_adapter(ctx)
        if adapter.nil?
          flush.call
          return
        end

        enabled = ctx.operation.class.settings_for(:transaction).fetch(:enabled, true)
        if enabled || adapter.after_commit_supported?
          adapter.after_commit(&flush)
        else
          flush.call
        end
      end
    end
  end
end
