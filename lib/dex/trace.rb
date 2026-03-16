# frozen_string_literal: true

module Dex
  module Trace
    FIBER_KEY = :_dex_trace
    FRAME_TYPES = %i[actor operation handler].freeze

    class << self
      def start(actor: nil, trace_id: nil)
        previous = dump_state
        set_state(trace_id: (trace_id || Dex::Id.generate("tr_")).to_s, frames: [], event_context: nil)
        state[:frames] << normalize_actor(actor) if actor
        yield
      ensure
        restore_state(previous)
      end

      def ensure_started!(trace_id: nil)
        return false if active?

        state[:trace_id] = (trace_id || Dex::Id.generate("tr_")).to_s
        true
      end

      def active?
        !trace_id.nil?
      end

      def with_frame(frame)
        auto_started = ensure_started!
        pushed = false
        push(frame)
        pushed = true
        yield
      ensure
        pop if pushed
        stop! if auto_started
      end

      def with_event_context(event)
        auto_started = ensure_started!(trace_id: event.trace_id)
        previous = state[:event_context]
        state[:event_context] = build_event_context(event)
        yield
      ensure
        state[:event_context] = previous
        stop! if auto_started
      end

      def restore_event_context(event_id:, trace_id:, event_class: nil, event_ancestry: [])
        previous = dump_state
        effective_trace_id = trace_id&.to_s || state[:trace_id]
        set_state(
          trace_id: effective_trace_id,
          frames: normalize_frames(state[:frames]),
          event_context: {
            id: event_id&.to_s,
            trace_id: effective_trace_id,
            event_class: event_class,
            event_ancestry: Array(event_ancestry).compact.map(&:to_s)
          }
        )
        yield
      ensure
        restore_state(previous)
      end

      def push(frame)
        state[:frames] << normalize_frame(frame)
      end

      def pop
        state[:frames].pop
      end

      def current
        deep_copy(state[:frames])
      end

      def trace_id
        state[:trace_id]
      end

      def current_id
        state[:frames].last&.dig(:id)
      end

      def actor
        frame = state[:frames].find { |entry| entry[:type] == :actor }
        frame ? deep_copy(frame) : nil
      end

      def current_event_id
        current_event_context&.dig(:id)
      end

      def current_event_context
        context = state[:event_context]
        return deep_copy(context) if context

        handler = state[:frames].reverse.find { |frame| frame[:type] == :handler && frame[:event_id] }
        return nil unless handler

        {
          id: handler[:event_id],
          trace_id: trace_id,
          event_class: handler[:event_class],
          event_ancestry: deep_copy(Array(handler[:event_ancestry]))
        }
      end

      def dump
        return nil unless active?

        data = {
          trace_id: trace_id,
          frames: current
        }
        data[:event_context] = deep_copy(state[:event_context]) if state[:event_context]
        data
      end

      def restore(data)
        return yield unless data

        previous = dump_state
        set_state(
          trace_id: fetch_value(data, :trace_id)&.to_s,
          frames: normalize_frames(fetch_value(data, :frames)),
          event_context: normalize_event_context(fetch_value(data, :event_context))
        )
        yield
      ensure
        restore_state(previous)
      end

      def to_s
        current.filter_map { |frame| format_frame(frame) }.join(" > ")
      end

      def clear!
        Fiber[FIBER_KEY] = nil
      end
      alias_method :stop!, :clear!

      private

      def state
        Fiber[FIBER_KEY] ||= { trace_id: nil, frames: [], event_context: nil }
      end

      def set_state(trace_id:, frames:, event_context:)
        Fiber[FIBER_KEY] = {
          trace_id: trace_id,
          frames: frames,
          event_context: event_context
        }
      end

      def dump_state
        s = state
        return nil unless s[:trace_id] || !s[:frames].empty? || s[:event_context]

        {
          trace_id: s[:trace_id],
          frames: deep_copy(s[:frames]),
          event_context: deep_copy(s[:event_context])
        }
      end

      def restore_state(previous)
        if previous
          set_state(
            trace_id: previous[:trace_id],
            frames: normalize_frames(previous[:frames]),
            event_context: normalize_event_context(previous[:event_context])
          )
        else
          clear!
        end
      end

      def normalize_frames(frames)
        Array(frames).map { |frame| normalize_frame(frame) }
      end

      def normalize_actor(actor)
        raise ArgumentError, "actor must be a Hash" unless actor.is_a?(Hash)

        normalized = symbolize(actor)
        actor_type = normalized[:type]
        raise ArgumentError, "actor must include :type" if actor_type.nil? || actor_type.to_s.strip.empty?

        frame = { type: :actor, actor_type: actor_type.to_s }
        frame[:id] = normalized[:id].to_s if normalized.key?(:id) && !normalized[:id].nil?

        normalized.each do |key, value|
          next if %i[type id].include?(key)

          frame[key] = deep_copy(value)
        end

        frame
      end

      def normalize_frame(frame)
        raise ArgumentError, "trace frame must be a Hash" unless frame.is_a?(Hash)

        normalized = symbolize(frame)
        type = normalized[:type]&.to_sym
        raise ArgumentError, "trace frame type is required" unless type
        raise ArgumentError, "unknown trace frame type: #{type.inspect}" unless FRAME_TYPES.include?(type)

        normalized[:type] = type
        normalized[:id] = normalized[:id].to_s if normalized.key?(:id) && !normalized[:id].nil?
        normalized[:actor_type] = normalized[:actor_type].to_s if normalized.key?(:actor_type) && !normalized[:actor_type].nil?
        normalized[:event_id] = normalized[:event_id].to_s if normalized.key?(:event_id) && !normalized[:event_id].nil?
        normalized[:event_ancestry] = Array(normalized[:event_ancestry]).compact.map(&:to_s) if normalized.key?(:event_ancestry)
        normalized
      end

      def normalize_event_context(context)
        return nil unless context

        {
          id: fetch_value(context, :id)&.to_s,
          trace_id: fetch_value(context, :trace_id)&.to_s,
          event_class: fetch_value(context, :event_class),
          event_ancestry: Array(fetch_value(context, :event_ancestry)).compact.map(&:to_s)
        }
      end

      def build_event_context(event)
        {
          id: event.id.to_s,
          trace_id: event.trace_id.to_s,
          event_class: event.class.name,
          event_ancestry: Array(event.metadata.event_ancestry).compact.map(&:to_s)
        }
      end

      def symbolize(hash)
        hash.each_with_object({}) do |(key, value), result|
          result[key.respond_to?(:to_sym) ? key.to_sym : key] = deep_copy(value)
        end
      end

      def deep_copy(value)
        case value
        when Hash
          value.each_with_object({}) { |(key, nested), result| result[key] = deep_copy(nested) }
        when Array
          value.map { |nested| deep_copy(nested) }
        else
          value
        end
      end

      def fetch_value(hash, key)
        hash[key] || hash[key.to_s]
      end

      def format_frame(frame)
        case frame[:type]
        when :actor
          return nil unless frame[:actor_type]

          frame[:id] ? "#{frame[:actor_type]}:#{frame[:id]}" : frame[:actor_type]
        when :operation
          name = frame[:class] || "Operation"
          id = display_id(frame[:id])
          id ? "#{name}(#{id})" : name
        when :handler
          event_class = frame[:event_class] || "Event"
          handler_name = frame[:class] || "Handler"
          id = display_id(frame[:id])
          id ? "[#{event_class}] #{handler_name}(#{id})" : "[#{event_class}] #{handler_name}"
        end
      end

      def display_id(id)
        return nil unless id

        prefix, suffix = id.split("_", 2)
        return id[0, 10] unless suffix

        "#{prefix}_#{suffix[0, 7]}"
      end
    end
  end
end
