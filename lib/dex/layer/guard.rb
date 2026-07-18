# frozen_string_literal: true

module Dex
  class Layer
    class Guard < Layer
      GuardDefinition = Data.define(:name, :message, :requires, :block)

      # Deduplicates by name, with a child's redeclaration replacing the
      # parent's in place (keeping the parent's evaluation position). Ruby
      # hashes preserve the original key position on update, and inherited_list
      # is parent-first, so `h[g.name] = g` gives exactly in-place override.
      def self.definitions(klass)
        inherited_list(klass, :@_guards)
          .each_with_object({}) { |g, h| h[g.name] = g }
          .values
      end

      def self.register(klass, definition)
        list = klass.instance_variable_get(:@_guards)
        unless list
          list = []
          klass.instance_variable_set(:@_guards, list)
        end
        list << definition
      end

      # Only rejects duplicates within a single class. A subclass may
      # redeclare an inherited guard to override it (consistent with
      # rescue_from, settings, and Query filters/sorts).
      def self.validate_unique!(klass, code)
        own_names = (klass.instance_variable_get(:@_guards) || []).map(&:name)
        raise ArgumentError, "duplicate guard name :#{code}" if own_names.include?(code)
      end

      def self.normalize_requires!(klass, code, requires) # rubocop:disable Metrics/MethodLength
        return [] if requires.nil?

        deps = Array(requires)
        invalid = deps.reject { |d| d.is_a?(Symbol) }
        if invalid.any?
          raise ArgumentError,
            "guard :#{code} requires: must be Symbol(s), got: #{invalid.map(&:inspect).join(", ")}"
        end

        all_names = definitions(klass).map(&:name)
        deps.each do |dep|
          unless all_names.include?(dep)
            raise ArgumentError,
              "guard :#{code} requires :#{dep}, but no guard with that name has been declared"
          end
        end

        deps.freeze
      end

      private_class_method :register, :validate_unique!, :normalize_requires!

      module DSL
        def guard(code, message = nil, requires: nil, &block)
          raise ArgumentError, "guard code must be a Symbol, got: #{code.inspect}" unless code.is_a?(Symbol)
          raise ArgumentError, "guard requires a block" unless block

          requires = Guard.send(:normalize_requires!, self, code, requires)
          Guard.send(:validate_unique!, self, code)
          Guard.send(:register, self, GuardDefinition.new(name: code, message: message, requires: requires,
            block: block))

          # Auto-declare the error code, carrying the guard's message so
          # error!(:guard_code) from perform inherits the guard's copy.
          # Registered with source :guard so the error catalog can tell
          # guard-backed codes from explicit `error` declarations.
          Layer::Result.register_error(self, code, message, source: :guard) if respond_to?(:error)
        end

        def callable(**kwargs)
          instance = new(**kwargs)
          ctx = Execution.new(instance)
          layer = Layer::Guard.new
          failures = layer.evaluate(ctx)
          if failures.empty?
            Dex::Ok.new(nil, source: self)
          else
            first = failures.first
            error = Dex::Error.new(first[:guard], first[:message], details: failures)
            Dex::Err.new(error, source: self)
          end
        end

        def callable?(*args, **kwargs)
          if args.size > 1
            raise ArgumentError, "callable? accepts at most one guard name, got #{args.size} arguments"
          end

          if args.first
            guard_name = args.first
            unless guard_name.is_a?(Symbol)
              raise ArgumentError, "guard name must be a Symbol, got: #{guard_name.inspect}"
            end
            defs = Guard.definitions(self)
            unless defs.any? { |g| g.name == guard_name }
              raise ArgumentError,
                "unknown guard :#{guard_name}. Declared: #{defs.map(&:name).map(&:inspect).join(", ")}"
            end
            instance = new(**kwargs)
            ctx = Execution.new(instance)
            layer = Layer::Guard.new
            # A guard skipped because a `requires:` dependency failed never
            # ran, so the operation is not callable through it. Only a guard
            # that actually passed counts as callable.
            result = layer.evaluate_all(ctx).find { |r| r[:name] == guard_name }
            result[:passed] == true
          else
            callable(**kwargs).ok?
          end
        end
      end

      def call(ctx, &next_step)
        guards = Guard.definitions(ctx.operation.class)
        return next_step.call if guards.empty?

        failures = evaluate_with_rescue(ctx)
        unless failures.empty?
          first = failures.first
          ctx.operation.send(:error!, first[:guard], first[:message], details: failures)
        end

        next_step.call
      end

      # A guard block that raises is still subject to rescue_from: the
      # exception is converted before it leaves the guard layer. Rescue sits
      # below Guard in the pipeline, so it would never see a guard-block
      # exception otherwise. Only the pipeline path converts; callable /
      # callable? / explain evaluate raw by design.
      def evaluate_with_rescue(ctx)
        evaluate(ctx)
      rescue Dex::Error
        raise
      rescue => e
        handler = Layer::Rescue.handler_for(ctx.operation.class, e)
        raise unless handler

        raise Layer::Rescue.convert(e, handler)
      end

      def evaluate(ctx)
        evaluate_all(ctx).filter_map do |r|
          next if r[:passed] || r[:skipped]

          { guard: r[:name], message: r[:message] }
        end
      end

      # Evaluates every guard and returns one result hash per guard, in
      # declaration order. This is the canonical result shape, used as-is
      # by explain:
      #   { name:, passed: true }
      #   { name:, passed: false, message: }
      #   { name:, passed: false, skipped: true }   (requires: dependency failed)
      def evaluate_all(ctx)
        blocked_names = Set.new
        Guard.definitions(ctx.operation.class).map do |guard|
          if guard.requires.any? { |dep| blocked_names.include?(dep) }
            blocked_names << guard.name
            { name: guard.name, passed: false, skipped: true }
          elsif threat_detected?(ctx, guard)
            blocked_names << guard.name
            { name: guard.name, passed: false, message: guard.message || guard.name.to_s }
          else
            { name: guard.name, passed: true }
          end
        end
      end

      def explain(ctx)
        return { passed: false, results: [] } unless ctx

        results = evaluate_all(ctx)
        { passed: results.all? { |r| r[:passed] }, results: results }
      end

      private

      def threat_detected?(ctx, guard)
        threat = catch(:_dex_halt) { ctx.operation.instance_exec(&guard.block) }
        if threat.is_a?(Dex::Halt)
          raise ArgumentError,
            "guard :#{guard.name} must return truthy/falsy, not call error!/success!"
        end

        threat
      end
    end
  end
end
