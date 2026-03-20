# frozen_string_literal: true

module Dex
  class Layer
    class Lock < Layer
      module DSL
        def advisory_lock(key = nil, **options, &block)
          validate_options!(options, %i[timeout], :advisory_lock)

          lock_key = block || key

          unless lock_key.nil? || lock_key.is_a?(String) || lock_key.is_a?(Symbol) || lock_key.is_a?(Proc)
            raise ArgumentError, "advisory_lock key must be a String, Symbol, or Proc, got: #{lock_key.class}"
          end

          if options.key?(:timeout) && !options[:timeout].is_a?(Numeric)
            raise ArgumentError, "advisory_lock :timeout must be Numeric, got: #{options[:timeout].inspect}"
          end

          set(:advisory_lock, enabled: true, key: lock_key, **options)
        end
      end

      def call(ctx, &next_step)
        enabled?(ctx) ? execute(ctx) { next_step.call } : next_step.call
      end

      # Public — used by Explain for key introspection
      def resolve_key(ctx)
        key = ctx.operation.class.settings_for(:advisory_lock)[:key]
        case key
        when String then key
        when Symbol then ctx.operation.send(key)
        when Proc then ctx.operation.instance_exec(&key)
        when nil then ctx.operation.class.name || raise(ArgumentError, "Anonymous classes must provide an explicit lock key")
        else raise ArgumentError, "Unsupported advisory_lock key type: #{key.class}"
        end
      end

      private

      def enabled?(ctx)
        ctx.operation.class.settings_for(:advisory_lock).fetch(:enabled, false)
      end

      def lock_options(ctx)
        opts = {}
        timeout = ctx.operation.class.settings_for(:advisory_lock)[:timeout]
        opts[:timeout_seconds] = timeout if timeout
        opts
      end

      def execute(ctx, &block)
        ensure_loaded!
        key = resolve_key(ctx)
        ActiveRecord::Base.with_advisory_lock!(key, **lock_options(ctx), &block)
      rescue => e
        if defined?(WithAdvisoryLock::FailedToAcquireLock) && e.is_a?(WithAdvisoryLock::FailedToAcquireLock)
          raise Dex::Error.new(:lock_timeout, "Could not acquire advisory lock: #{key}")
        end

        raise
      end

      def ensure_loaded!
        unless defined?(ActiveRecord::Base)
          raise LoadError, "advisory_lock requires ActiveRecord and is not supported in Mongoid-only apps."
        end

        unless defined?(WithAdvisoryLock::FailedToAcquireLock)
          raise LoadError,
            "with_advisory_lock gem is required for advisory locking. Add 'with_advisory_lock' to your Gemfile."
        end

        return if ActiveRecord::Base.respond_to?(:with_advisory_lock!)

        raise LoadError,
          "with_advisory_lock gem is required for advisory locking. Add 'with_advisory_lock' to your Gemfile."
      end
    end
  end
end
