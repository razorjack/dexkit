# frozen_string_literal: true

module Dex
  class Lifecycle
    class Accessor
      attr_reader :record, :lifecycle_class

      def initialize(record:, lifecycle_class:)
        @record = record
        @lifecycle_class = lifecycle_class
        @staged = []
      end

      def stage
        @stage_proxy ||= StageProxy.new(self)
      end

      def available_transitions
        current = _current_state
        @lifecycle_class.transitions_defs.select { |t| t.from.map(&:to_s).include?(current) }.map do |t|
          t.name
        end.select do |name|
          can?(name)
        end
      end

      def in_state?(*states)
        current = _current_state
        states.any? { |s| s.to_s == current }
      end

      def history
        column = @lifecycle_class.history_column
        return [] unless column

        raw = @record.read_attribute(column) || []
        raw.map { |entry| _build_history_entry(entry) }
      end

      def last_entry_for(state_name)
        target = state_name.to_s
        history.reverse.find { |entry| entry.state == target }
      end

      def staged?
        !@staged.empty?
      end

      def staged_transitions
        @staged.map(&:name)
      end

      def unstage!
        return self if @staged.empty?

        if @record.respond_to?(:restore_attributes)
          columns_to_restore = [@lifecycle_class.state_column]
          columns_to_restore << @lifecycle_class.history_column if @lifecycle_class.history_column
          @record.restore_attributes(columns_to_restore.map(&:to_s))
        elsif @record.respond_to?(:reset_attribute!)
          @record.reset_attribute!(@lifecycle_class.state_column)
          @record.reset_attribute!(@lifecycle_class.history_column) if @lifecycle_class.history_column
        end
        @staged.clear
        self
      end

      def _record_staged(entry)
        @staged << entry
      end

      def _flush!
        return if @staged.empty?

        flushed = @staged.dup
        @staged.clear
        flushed.each do |staged|
          _run_after_callbacks_for(staged)
        end
      end

      def _clear!
        @staged.clear
      end

      def _reset!
        @staged.clear
      end

      def can?(transition_name)
        transition = @lifecycle_class.find_transition(transition_name)
        return false unless transition
        return false unless transition.from.map(&:to_s).include?(_current_state)

        guards = @lifecycle_class.guards_for(transition_name)
        return true if guards.empty?

        ctx = Runner::GuardContext.new(
          record: @record,
          from: _current_state,
          to: transition.to.to_s,
          via: transition.name
        )

        guards.none? { |g| ctx.instance_exec(&g.block) }
      end

      def method_missing(name, *args, **kwargs, &block)
        transition_name, kind = _parse_transition_method(name)
        return super unless transition_name

        case kind
        when :bang
          Runner.execute(
            lifecycle_class: @lifecycle_class,
            record: @record,
            transition_name: transition_name,
            meta: kwargs[:meta] || {}
          )
        when :safe
          safe_call {
            Runner.execute(lifecycle_class: @lifecycle_class, record: @record,
              transition_name: transition_name, meta: kwargs[:meta] || {})
          }
        when :can
          can?(transition_name)
        end
      end

      def respond_to_missing?(name, include_private = false)
        transition_name, = _parse_transition_method(name)
        return true if transition_name

        super
      end

      private

      def _parse_transition_method(name)
        s = name.to_s
        if s.end_with?("!")
          base = s.chomp("!").to_sym
          return [base, :bang] if @lifecycle_class.find_transition(base)
        elsif s.start_with?("can_") && s.end_with?("?")
          base = s[4..-2].to_sym
          return [base, :can] if @lifecycle_class.find_transition(base)
        else
          base = s.to_sym
          return [base, :safe] if @lifecycle_class.find_transition(base)
        end
        [nil, nil]
      end

      def safe_call
        value = yield
        Dex::Ok.new(value, source: @lifecycle_class)
      rescue Dex::Error => e
        Dex::Err.new(e, source: @lifecycle_class)
      end

      def _current_state
        value = @record.read_attribute(@lifecycle_class.state_column)
        value&.to_s || @lifecycle_class.initial_state.to_s
      end

      def _build_history_entry(raw)
        at_value = raw["at"] || raw[:at]
        at_parsed =
          if at_value.is_a?(Time)
            at_value.utc
          elsif at_value.is_a?(String)
            Time.parse(at_value).utc
          end

        trace = raw["trace"] || raw[:trace]
        meta = raw["meta"] || raw[:meta]

        HistoryEntry.new(
          state: (raw["state"] || raw[:state])&.to_s,
          via: (raw["via"] || raw[:via])&.to_s,
          at: at_parsed,
          meta: meta,
          trace: trace
        )
      end

      def _run_after_callbacks_for(staged)
        callbacks = @lifecycle_class.callbacks_for(staged.name, :after)
        return if callbacks.empty?

        ctx = Runner::TransitionContext.new(
          record: @record,
          meta: staged.meta,
          from: staged.from,
          to: staged.to,
          via: staged.name
        )

        callbacks.each do |cb|
          ctx.instance_exec(&cb.block)
        end
      end
    end
  end
end
