# frozen_string_literal: true

module Dex
  class Lifecycle
    # Shared transition pipeline for hard and stage paths.
    class Runner
      # Context object passed to before/after callback blocks.
      class TransitionContext
        attr_reader :record, :meta, :from, :to, :via, :trace

        def initialize(record:, meta:, from:, to:, via:, trace: nil)
          @record = record
          @meta = meta
          @from = from
          @to = to
          @via = via
          @trace = trace
        end
      end

      # Context object passed to guard blocks. Guards have no meta -- they
      # check whether a transition is structurally possible, not whether a
      # specific invocation is valid.
      class GuardContext
        attr_reader :record, :from, :to, :via

        def initialize(record:, from:, to:, via:)
          @record = record
          @from = from
          @to = to
          @via = via
        end
      end

      def self.execute(lifecycle_class:, record:, transition_name:, meta: {}, stage: false)
        new(
          lifecycle_class: lifecycle_class,
          record: record,
          transition_name: transition_name,
          meta: meta,
          stage: stage
        ).call
      end

      def initialize(lifecycle_class:, record:, transition_name:, meta:, stage:)
        @lifecycle_class = lifecycle_class
        @record = record
        @transition_name = transition_name
        @meta = meta || {}
        @stage = stage

        unless @meta.is_a?(Hash)
          raise ArgumentError,
            "transition :#{transition_name} meta: must be a Hash, got #{@meta.class} #{@meta.inspect}"
        end
      end

      def call
        transition = resolve_transition!
        verify_from_state!(transition)
        evaluate_guards!(transition)

        from_state = current_state
        to_state = transition.to.to_s
        history_entry = History.entry(state: to_state, via: transition.name, meta: @meta)

        ctx = TransitionContext.new(
          record: @record,
          meta: @meta,
          from: from_state,
          to: to_state,
          via: transition.name,
          trace: history_entry["trace"]
        )

        run_before_callbacks(transition, ctx)

        apply_state_change(transition)
        append_history(history_entry)

        @record.lifecycle._record_staged(
          StagedTransition.new(
            name: transition.name,
            meta: @meta,
            from: from_state,
            to: to_state,
            trace_snapshot: history_entry["trace"]
          )
        )

        save_record! unless @stage

        to_state
      end

      private

      def resolve_transition!
        transition = @lifecycle_class.find_transition(@transition_name)
        unless transition
          known = @lifecycle_class.transition_names.map { |n| ":#{n}" }.join(", ")
          raise Dex::Error.new(
            :unknown_transition,
            "#{@lifecycle_class.name || "Lifecycle"} has no transition :#{@transition_name}. " \
              "Declared transitions: #{known}."
          )
        end
        transition
      end

      def verify_from_state!(transition)
        from_strings = transition.from.map(&:to_s)
        return if from_strings.include?(current_state)

        available = @lifecycle_class.transitions_defs
          .select { |t| t.from.map(&:to_s).include?(current_state) }
          .map(&:name)
        available_s = available.empty? ? "(none)" : available.map(&:to_s).join(", ")
        raise Dex::Error.new(
          :invalid_transition,
          "#{@lifecycle_class.name || "Lifecycle"} cannot transition " \
            "#{@record.class.name}##{@record.id} via :#{transition.name} -- current state is " \
            "#{current_state.inspect}, but :#{transition.name} requires: " \
            "#{from_strings.join(", ")}. Available transitions from #{current_state.inspect}: #{available_s}."
        )
      end

      def evaluate_guards!(transition)
        guards = @lifecycle_class.guards_for(transition.name)
        return if guards.empty?

        ctx = GuardContext.new(
          record: @record,
          from: current_state,
          to: transition.to.to_s,
          via: transition.name
        )

        guards.each do |guard|
          threat = ctx.instance_exec(&guard.block)
          raise guard_error(guard, transition) if threat
        end
      end

      # The error's backtrace leads with the guard block's source location, so
      # a failure points straight at the line that declared the condition.
      def guard_error(guard, transition)
        message = "#{@lifecycle_class.name || "Lifecycle"} cannot transition " \
          "#{@record.class.name}##{@record.id} via :#{transition.name} -- guard :#{guard.code} failed"
        message += ": #{guard.message.inspect}" if guard.message

        error = Dex::Error.new(guard.code, "#{message}.")
        file, line = guard.block.source_location
        error.set_backtrace(["#{file}:#{line}:in `guard :#{guard.code}'"] + caller) if file
        error
      end

      def run_before_callbacks(transition, ctx)
        callbacks = @lifecycle_class.callbacks_for(transition.name, :before)
        callbacks.each do |cb|
          ctx.instance_exec(&cb.block)
        end
      end

      def apply_state_change(transition)
        @record.write_attribute(@lifecycle_class.state_column, transition.to.to_s)
      end

      def append_history(entry)
        history_column = @lifecycle_class.history_column
        return unless history_column

        current = @record.read_attribute(history_column) || []
        @record.write_attribute(history_column, current + [entry])
      end

      def save_record!
        @record.save!
      rescue => e
        if backend.concurrent_save_error?(e)
          raise ConcurrentTransition,
            "#{@lifecycle_class.name || "Lifecycle"} could not transition " \
              "#{@record.class.name}##{@record.id} via :#{@transition_name} -- " \
              "the record was modified concurrently. Reload and retry."
        end
        raise
      end

      def current_state
        @lifecycle_class.current_state_for(@record)
      end

      def backend
        @lifecycle_class._backend
      end
    end
  end
end
