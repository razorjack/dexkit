# frozen_string_literal: true

module Dex
  module Executable
    def self.included(base)
      base.include(Dex::Settings)
      base.extend(ClassMethods)
    end

    module ClassMethods
      def inherited(subclass)
        subclass.instance_variable_set(:@_pipeline, pipeline.dup)
        super
      end

      def pipeline
        @_pipeline ||= Pipeline.new
      end

      # Classes that go through Executable#call! but shouldn't show up as
      # operations in instrumentation return false (see Dispatched).
      def _emits_operation_lifecycle?
        true
      end

      def use(layer_class, as: nil, before: nil, after: nil, at: nil)
        unless layer_class.is_a?(Class) && layer_class <= Dex::Layer
          raise ArgumentError, "use expects a Dex::Layer subclass, got: #{layer_class.inspect}"
        end
        layer_name = as || _derive_layer_name(layer_class)
        pipeline.add(layer_name, layer: layer_class, before: before, after: after, at: at)
        extend(layer_class::DSL) if defined?(layer_class::DSL)
        include(layer_class::InstanceMethods) if defined?(layer_class::InstanceMethods)
      end

      private

      def _derive_layer_name(layer_class)
        base = layer_class.name&.split("::")&.last
        raise ArgumentError, "anonymous layer classes require explicit as: parameter" unless base

        base.sub(/Layer\z/, "")
          .gsub(/([a-z])([A-Z])/, '\1_\2')
          .downcase
          .to_sym
      end
    end

    # With no arguments, returns the live meta hash so perform can read it and
    # mutate it (`meta[:key] = v`). With values, merges them and returns self
    # for chaining (`op.meta(a: 1).call`). Note that layers see `ctx.meta`, a
    # frozen deep-copied snapshot taken at call start, so mutations during
    # perform don't reach layers mid-flight.
    def meta(**values)
      @_dex_meta ||= {}
      return @_dex_meta if values.empty?

      @_dex_meta.merge!(values)
      self
    end

    def call
      result = call!
      Dex::Ok.new(result, source: self.class)
    rescue Dex::Error => e
      Dex::Err.new(e, source: self.class)
    end

    def call!
      execution_id = defined?(@_dex_execution_id) ? @_dex_execution_id : nil
      meta = defined?(@_dex_meta) ? @_dex_meta : nil
      ticketed = defined?(@_dex_ticketed) && @_dex_ticketed
      ctx = Execution.new(self, id: execution_id, id_prefix: _id_prefix, meta: meta, ticketed: ticketed)

      # Authorization evaluation is executor-owned, not a pipeline layer:
      # the pipeline is user-composable (at: :outer wraps everything), so
      # nothing inside it can be a security boundary. No entry to remove,
      # reorder, shadow, or wrap. No-op for classes without authorization.
      _authorize!(ctx)

      begin
        if self.class._emits_operation_lifecycle? &&
            Dex::Instrumentation.interested?(:operation_started, :operation_finished)
          params_snapshot = _params_for_instrumentation
          Dex::Instrumentation.lifecycle(
            start_event: :operation_started,
            finish_event: :operation_finished,
            source: self.class,
            # trace_id is still nil at start (Layer::Trace hasn't pushed
            # our frame yet), but any ambient outer trace is visible.
            start_payload: {
              class: self.class,
              execution_id: ctx.id,
              trace_id: Dex::Trace.trace_id,
              params: params_snapshot
            },
            # Evaluated lazily so ctx.trace_id reflects what Layer::Trace
            # populated inside the pipeline.
            finish_payload: -> {
              {
                class: self.class,
                execution_id: ctx.id,
                trace_id: ctx.trace_id,
                params: params_snapshot
              }
            }
          ) { self.class.pipeline.execute(ctx) { perform } }
        else
          self.class.pipeline.execute(ctx) { perform }
        end
      ensure
        # Execution identity (set by TicketJob / Event::Handler before call!)
        # is consume-once: clear it so a repeat call on the same instance gets
        # a fresh execution id. Meta is NOT cleared - user-attached meta
        # persists across calls, and perform can read it via `meta`.
        @_dex_execution_id = nil
        @_dex_ticketed = false
      end
    end

    private

    def _authorize!(_ctx)
    end

    # Snapshot of prop values for instrumentation. The outer hash is frozen
    # and mutable built-ins (Array, Hash, String) are recursively copied and
    # frozen so a subscriber cannot turn telemetry into an accidental
    # mutation hook by poking at payload[:params] or its nested values.
    def _params_for_instrumentation
      result = self.class.literal_properties.each_with_object({}) do |prop, h|
        name = prop.name
        next unless instance_variable_defined?(:"@#{name}")

        value = instance_variable_get(:"@#{name}")
        h[name] = _deep_frozen_copy(value)
      end
      result.freeze
    end

    # Returns a deep-frozen copy of value for common mutable built-ins.
    # Non-builtin objects (ActiveRecord models, mocks, PORO domain objects)
    # pass through as-is — they usually aren't safe to dup and aren't what
    # users tend to mutate through an instrumentation payload.
    def _deep_frozen_copy(value)
      case value
      when NilClass, TrueClass, FalseClass, Numeric, Symbol then value
      when Array then value.map { |v| _deep_frozen_copy(v) }.freeze
      when Hash then value.each_with_object({}) { |(k, v), h| h[k] = _deep_frozen_copy(v) }.freeze
      when String then value.dup.freeze
      else value
      end
    end

    def _id_prefix = "op_"

    # Skeleton for classes users call directly (Operation, Func):
    # Klass.call / Klass.call! build an instance and run it, and perform is
    # private with a no-op default. Include after Executable.
    module Callable
      def self.included(base)
        base.extend(ClassMethods)
      end

      module ClassMethods
        def call(**kwargs)
          new(**kwargs).call
        end

        def call!(**kwargs)
          new(**kwargs).call!
        end

        def method_added(method_name)
          super
          private :perform if method_name == :perform
        end
      end

      private

      def perform(*, **)
      end
    end

    # Skeleton for classes the framework runs on the user's behalf
    # (Event::Handler, Webhook): call / call! are private and cannot be
    # redefined, subclasses must implement perform, and the generic
    # :operation_* lifecycle events don't fire because these classes
    # instrument through their own channels. Include after Executable.
    module Dispatched
      def self.included(base)
        # Before the hook below exists: privatizing an inherited method
        # fires method_added for it.
        base.send(:private, :call, :call!)
        base.extend(ClassMethods)
      end

      module ClassMethods
        def _emits_operation_lifecycle?
          false
        end

        def method_added(method_name)
          super

          if method_name == :call || method_name == :call!
            raise ArgumentError, "#{Dex.label(self)} must not define ##{method_name} — define #perform instead"
          end

          private :perform if method_name == :perform
        end
      end

      private

      def perform
        raise NotImplementedError, "#{self.class.name} must implement #perform"
      end
    end
  end
end
