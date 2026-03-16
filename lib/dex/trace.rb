# frozen_string_literal: true

require_relative "trace/frame"

module Dex
  module Trace
    FIBER_KEY = :_dex_trace

    class << self
      def start(actor: nil, trace_id: nil)
        previous = dump_state
        set_state(trace_id: (trace_id || Dex::Id.generate("tr_")).to_s, frames: [], event_context: nil)
        state[:frames] << Frame::Actor.from_user_hash(actor) if actor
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
          frames: state[:frames].dup,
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
        state[:frames] << (frame.is_a?(Data) ? frame : Frame.build(frame))
      end

      def pop
        state[:frames].pop
      end

      def current
        state[:frames].dup
      end

      def trace_id
        state[:trace_id]
      end

      def current_id
        state[:frames].last&.id
      end

      def actor
        state[:frames].find { |entry| entry.type == :actor }
      end

      def current_event_id
        current_event_context&.dig(:id)
      end

      def current_event_context
        context = state[:event_context]
        return deep_copy(context) if context

        handler = state[:frames].reverse.find { |frame| frame.type == :handler && frame.event_id }
        return nil unless handler

        {
          id: handler.event_id,
          trace_id: trace_id,
          event_class: handler.event_class,
          event_ancestry: Array(handler.event_ancestry).dup
        }
      end

      def dump
        return nil unless active?

        data = {
          trace_id: trace_id,
          frames: state[:frames].map(&:to_h)
        }
        data[:event_context] = deep_copy(state[:event_context]) if state[:event_context]
        data
      end

      def restore(data)
        return yield unless data

        previous = dump_state
        set_state(
          trace_id: fetch_value(data, :trace_id)&.to_s,
          frames: build_frames(fetch_value(data, :frames)),
          event_context: normalize_event_context(fetch_value(data, :event_context))
        )
        yield
      ensure
        restore_state(previous)
      end

      def to_s
        state[:frames].map(&:to_s).reject(&:empty?).join(" > ")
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
          frames: s[:frames].dup,
          event_context: deep_copy(s[:event_context])
        }
      end

      def restore_state(previous)
        if previous
          set_state(
            trace_id: previous[:trace_id],
            frames: previous[:frames],
            event_context: previous[:event_context]
          )
        else
          clear!
        end
      end

      def build_frames(frames)
        Array(frames).map { |frame| frame.is_a?(Data) ? frame : Frame.build(frame) }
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
    end
  end
end
