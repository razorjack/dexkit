# frozen_string_literal: true

module Dex
  class Lifecycle
    # Shared transition pipeline for hard and stage paths.
    class Runner
      # Context object passed to guard/before/after blocks.
      class TransitionContext
        attr_reader :record, :meta, :from, :to, :via

        def initialize(record:, meta:, from:, to:, via:)
          @record = record
          @meta = meta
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
      end

      def call
        transition = resolve_transition!
        verify_from_state!(transition)
        evaluate_guards!(transition)

        ctx = TransitionContext.new(
          record: @record,
          meta: @meta,
          from: current_state,
          to: transition.to.to_s,
          via: transition.name
        )

        run_before_callbacks(transition, ctx)

        from_state = current_state
        apply_state_change(transition)
        history_entry = build_history_entry(transition, from_state)
        append_history(history_entry)

        accessor = @record.lifecycle
        accessor._record_staged(
          StagedTransition.new(
            name: transition.name,
            meta: @meta,
            from: from_state,
            to: transition.to.to_s,
            trace_snapshot: history_entry[:trace]
          )
        )

        unless @stage
          begin
            @record.save!
          rescue => e
            if backend.concurrent_save_error?(e)
              raise ConcurrentTransition,
                "#{@lifecycle_class.name || "Lifecycle"} could not transition " \
                  "#{@record.class.name}##{@record.id} via :#{transition.name} -- " \
                  "the record was modified concurrently. Reload and retry."
            end
            raise
          end
        end

        transition.to.to_s
      end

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
        unless from_strings.include?(current_state)
          available = @lifecycle_class.transitions_defs
            .select { |t| t.from.map(&:to_s).include?(current_state) }
            .map { |t| t.name }
          available_s = available.empty? ? "(none)" : available.map { |n| n.to_s }.join(", ")
          raise Dex::Error.new(
            :invalid_transition,
            "#{@lifecycle_class.name || "Lifecycle"} cannot transition " \
              "#{@record.class.name}##{@record.id} via :#{transition.name} -- current state is " \
              "#{current_state.inspect}, but :#{transition.name} requires: " \
              "#{from_strings.join(", ")}. Available transitions from #{current_state.inspect}: #{available_s}."
          )
        end
      end

      def evaluate_guards!(transition)
        guards = @lifecycle_class.guards_for(transition.name)
        return if guards.empty?

        ctx = guard_context(transition)

        guards.each do |guard|
          threat = ctx.instance_exec(&guard.block)
          next unless threat

          raise Dex::Error.new(
            guard.code,
            "#{@lifecycle_class.name || "Lifecycle"} cannot transition " \
              "#{@record.class.name}##{@record.id} via :#{transition.name} -- guard :#{guard.code} " \
              "failed#{": #{guard.message.inspect}" if guard.message}."
          )
        end
      end

      def guard_context(transition)
        GuardContext.new(record: @record, from: current_state, to: transition.to.to_s, via: transition.name)
      end

      class GuardContext
        attr_reader :record, :from, :to, :via

        def initialize(record:, from:, to:, via:)
          @record = record
          @from = from
          @to = to
          @via = via
        end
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

      def build_history_entry(transition, from_state) # rubocop:disable Lint/UnusedMethodArgument
        entry = {
          "state" => transition.to.to_s,
          "via" => transition.name.to_s,
          "at" => Time.now.utc.iso8601(6)
        }

        unless @meta.nil? || @meta.empty?
          entry["meta"] = stringify_meta(@meta)
        end

        if Dex::Trace.active?
          trace = Dex::Trace.current.map(&:to_h)
          entry["trace"] = trace unless trace.empty?
        end

        entry
      end

      def stringify_meta(meta)
        meta.each_with_object({}) { |(k, v), h| h[k.to_s] = v }
      end

      def current_state
        value = @record.read_attribute(@lifecycle_class.state_column)
        value&.to_s || @lifecycle_class.initial_state.to_s
      end

      def backend
        @lifecycle_class._backend
      end
    end
  end
end
