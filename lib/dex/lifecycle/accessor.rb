# frozen_string_literal: true

module Dex
  class Lifecycle
    class Accessor
      # Transition methods accept only the meta: keyword. Shared by the
      # accessor and the stage proxy.
      def self.validate_transition_args!(method_name, args, kwargs)
        unless args.empty?
          raise ArgumentError,
            "#{method_name} accepts no positional arguments -- pass meta: instead. Got: #{args.inspect}"
        end

        unknown = kwargs.keys - [:meta]
        return if unknown.empty?

        raise ArgumentError,
          "#{method_name} accepts only the meta: keyword, got #{unknown.map(&:inspect).join(", ")}"
      end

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
        @lifecycle_class.transition_names.select { |name| can?(name) }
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

        columns = [@lifecycle_class.state_column]
        columns << @lifecycle_class.history_column if @lifecycle_class.history_column
        @lifecycle_class._backend.restore_columns(@record, columns)
        @staged.clear
        self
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

      def method_missing(name, *args, **kwargs, &block)
        transition_name, kind = _parse_transition_method(name)
        return super unless transition_name

        case kind
        when :bang
          Accessor.validate_transition_args!(name, args, kwargs)
          Runner.execute(
            lifecycle_class: @lifecycle_class,
            record: @record,
            transition_name: transition_name,
            meta: kwargs[:meta] || {}
          )
        when :safe
          Accessor.validate_transition_args!(name, args, kwargs)
          safe_call {
            Runner.execute(lifecycle_class: @lifecycle_class, record: @record,
              transition_name: transition_name, meta: kwargs[:meta] || {})
          }
        when :can
          if args.any? || kwargs.any?
            raise ArgumentError, "#{name} accepts no arguments"
          end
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
        @lifecycle_class.current_state_for(@record)
      end

      def _build_history_entry(raw)
        at_value = raw["at"] || raw[:at]
        at_parsed =
          if at_value.is_a?(Time)
            at_value.utc
          elsif at_value.is_a?(String)
            Time.parse(at_value).utc
          end

        HistoryEntry.new(
          state: (raw["state"] || raw[:state])&.to_s,
          via: (raw["via"] || raw[:via])&.to_s,
          at: at_parsed,
          meta: raw["meta"] || raw[:meta],
          trace: raw["trace"] || raw[:trace]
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
          via: staged.name,
          trace: staged.trace_snapshot
        )

        callbacks.each do |cb|
          ctx.instance_exec(&cb.block)
        end
      end
    end
  end
end
