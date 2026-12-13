# frozen_string_literal: true

module Dex
  class Layer
    class Guard < Layer
      GuardDefinition = Data.define(:name, :message, :requires, :block)
      EMPTY_REQUIRES = [].freeze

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
        own_list(klass, :@_guards) << definition
      end

      # Only rejects duplicates within a single class. A subclass may
      # redeclare an inherited guard to override it (consistent with
      # rescue_from, settings, and Query filters/sorts).
      def self.validate_unique!(klass, code)
        if own_list(klass, :@_guards).any? { |g| g.name == code }
          raise ArgumentError, "duplicate guard name :#{code}"
        end
      end

      def self.normalize_requires!(klass, code, requires) # rubocop:disable Metrics/MethodLength
        return EMPTY_REQUIRES if requires.nil?

        deps = Array(requires).dup
        invalid = deps.reject { |d| d.is_a?(Symbol) }
        if invalid.any?
          raise ArgumentError,
            "guard :#{code} requires: must be Symbol(s), got: #{invalid.map(&:inspect).join(", ")}"
        end

        names = definitions(klass).map(&:name)
        # A new guard is appended, so every declared guard runs before it. A
        # redeclared guard keeps the inherited guard's position, so it can
        # only depend on the guards ahead of that position.
        position = names.index(code)
        earlier = position ? names.first(position) : names
        deps.each do |dep|
          next if earlier.include?(dep)

          unless names.include?(dep)
            raise ArgumentError,
              "guard :#{code} requires :#{dep}, but no guard with that name has been declared"
          end

          raise ArgumentError,
            "guard :#{code} requires :#{dep}, but :#{dep} does not run before :#{code}. A redeclared " \
            "guard keeps the inherited guard's position, so it can only require guards declared " \
            "before it: #{earlier.empty? ? "none" : earlier.map(&:inspect).join(", ")}."
        end

        deps.freeze
      end

      private_class_method :register, :validate_unique!, :normalize_requires!

      module DSL
        def guard(code, message = nil, requires: nil, &block)
          raise ArgumentError, "guard code must be a Symbol, got: #{code.inspect}" unless code.is_a?(Symbol)
          unless message.nil? || message.is_a?(String)
            raise ArgumentError,
              "guard :#{code} message must be a String, got: #{message.inspect}. " \
              "Declare it as guard(:#{code}, \"Human-readable message\") { ... }."
          end
          raise ArgumentError, "guard requires a block" unless block

          Guard.send(:validate_unique!, self, code)
          requires = Guard.send(:normalize_requires!, self, code, requires)
          message = Dex::Deep.frozen_copy(message)
          Guard.send(:register, self, GuardDefinition.new(name: code, message: message, requires: requires,
            block: block))

          # Auto-declare the error code, carrying the guard's message so
          # error!(:guard_code) from perform inherits the guard's copy.
          # Registered with source :guard so the error catalog can tell
          # guard-backed codes from explicit `error` declarations.
          Layer::Result.register_error(self, code, message, source: :guard)
        end

        def callable(**kwargs)
          failures = Layer::Guard.new.evaluate(Execution.new(new(**kwargs)))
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

          return callable(**kwargs).ok? if args.empty?

          guard_name = args.first
          unless guard_name.is_a?(Symbol)
            raise ArgumentError, "guard name must be a Symbol, got: #{guard_name.inspect}"
          end
          defs = Guard.definitions(self)
          unless defs.any? { |g| g.name == guard_name }
            raise ArgumentError,
              "unknown guard :#{guard_name}. Declared: #{defs.map(&:name).map(&:inspect).join(", ")}"
          end
          # A guard skipped because a `requires:` dependency failed never
          # ran, so the operation is not callable through it. Only a guard
          # that actually passed counts as callable.
          results = Layer::Guard.new.evaluate_all(Execution.new(new(**kwargs)))
          results.find { |r| r[:name] == guard_name }[:passed] == true
        end
      end

      def call(ctx, &next_step)
        guards = Guard.definitions(ctx.operation.class)
        return next_step.call if guards.empty?

        # A guard block that raises is still subject to rescue_from. Rescue
        # sits below Guard in the pipeline, so it would never see a
        # guard-block exception otherwise. Only the pipeline path converts;
        # callable / callable? / explain evaluate raw by design.
        failures = Layer::Rescue.converting(ctx.operation.class) { evaluate(ctx) }
        unless failures.empty?
          first = failures.first
          ctx.operation.send(:error!, first[:guard], first[:message], details: failures)
        end

        next_step.call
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
            { name: guard.name, passed: false, message: failure_message(ctx, guard) }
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

      # A failing guard reports its own message, then the code's declared
      # message, then the code itself.
      def failure_message(ctx, guard)
        guard.message || Result.declared_message(ctx.operation.class, guard.name) || guard.name.to_s
      end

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
