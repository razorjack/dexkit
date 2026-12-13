# frozen_string_literal: true

module Dex
  class Layer
    class Transaction < Layer
      DEFERRED_CALLBACKS_KEY = :_dex_after_commit_queue

      # Whether klass runs inside a DB transaction: enabled in its settings
      # (the default) and an adapter is configured or detected.
      def self.enabled?(klass)
        klass.settings_for(:transaction).fetch(:enabled, true) && !adapter_for(klass).nil?
      end

      def self.adapter_for(klass)
        name = klass.settings_for(:transaction).fetch(:adapter, Dex.transaction_adapter)
        Operation::TransactionAdapter.for(name)
      end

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
            if options.key?(:adapter)
              raise ArgumentError,
                "#{Dex.label(self)} declares `transaction false` with adapter: #{options[:adapter].inspect}. " \
                "A disabled transaction uses no adapter; remove adapter:."
            end
            set :transaction, enabled: false
          when true, nil
            Transaction.send(:validate_adapter!, options[:adapter]) if options.key?(:adapter)
            set :transaction, enabled: true, **options
          when Symbol
            if options.key?(:adapter)
              raise ArgumentError,
                "#{Dex.label(self)} declares the transaction adapter twice: " \
                "`transaction #{enabled_or_options.inspect}, adapter: #{options[:adapter].inspect}`. " \
                "Use either `transaction #{enabled_or_options.inspect}` or `transaction adapter: ...`."
            end
            Transaction.send(:validate_adapter!, enabled_or_options)
            set :transaction, enabled: true, adapter: enabled_or_options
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
        enabled = Transaction.enabled?(ctx.operation.class)
        locked_refs = locked_ref_props(ctx.operation.class)
        if locked_refs.any? && !enabled
          raise ArgumentError,
            "#{Dex.label(ctx.operation.class)} declares _Ref(..., lock: true) " \
            "props but transactions are disabled - row locks require a transaction. " \
            "Enable the transaction or drop lock: true."
        end

        outermost = Fiber[DEFERRED_CALLBACKS_KEY].nil?
        Fiber[DEFERRED_CALLBACKS_KEY] = [] if outermost
        snapshot = Fiber[DEFERRED_CALLBACKS_KEY].length

        interceptor = if enabled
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
        adapter = Transaction.adapter_for(ctx.operation.class)
        interceptor = nil
        adapter.wrap do
          acquire_ref_locks(ctx, locked_refs) unless locked_refs.empty?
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
      #
      # lock! can raise (e.g. ActiveRecord::RecordNotFound if the row vanished
      # between find and lock). A matching rescue_from converts it before it
      # leaves the transaction layer, rolling the transaction back. Rescue
      # sits below Transaction in the pipeline, so it never sees these
      # otherwise.
      def acquire_ref_locks(ctx, locked_refs)
        Layer::Rescue.converting(ctx.operation.class) { lock_refs(ctx, locked_refs) }
      end

      def lock_refs(ctx, locked_refs)
        operation = ctx.operation
        rechecked_props = []
        locked_refs.each do |prop, shape|
          if shape.ref.scope
            reacquire_scoped_locked_ref(operation, prop, shape)
            rechecked_props << prop.name
          else
            value = operation.public_send(prop.name)
            next if value.nil?

            if shape.array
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
      def reacquire_scoped_locked_ref(operation, prop, shape)
        Dex::Authorize::RefResolver.relock!(operation, prop, array: shape.array)
      end

      # [prop, RefType::Shape] pairs for every lock-flagged _Ref prop, in
      # declaration order. Event::Handler also uses this layer and has no
      # props.
      def locked_ref_props(operation_class)
        return [] unless operation_class.respond_to?(:literal_properties)

        operation_class.literal_properties.filter_map do |prop|
          shape = Dex::RefType.unwrap(prop.type)
          [prop, shape] if shape&.ref&.lock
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
          "#{Dex.label(ctx.operation.class)} called error!/success! from an " \
          "after_commit callback - the transaction has already committed, so the operation's " \
          "outcome can no longer change. Raise an exception or handle the failure inside the callback."
      end

      # snapshot is nil when call raised before taking it; an enclosing
      # operation's queued callbacks must survive that.
      def discard_deferred_after(snapshot)
        Fiber[DEFERRED_CALLBACKS_KEY]&.slice!(snapshot..) if snapshot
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
        adapter = Transaction.adapter_for(ctx.operation.class)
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
