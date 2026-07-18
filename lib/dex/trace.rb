# frozen_string_literal: true

require_relative "trace/frame"
require_relative "trace/event_context"

module Dex
  module Trace
    FIBER_KEY = :_dex_trace

    class << self
      # Starting a trace — explicitly here or auto-started by a frame —
      # captures the identity stack as actor frames: history mirrors the
      # authority in effect when the trace began. Actors are installed via
      # Dex.with_actor, never through Trace.
      def start(trace_id: nil)
        previous = dump_state
        set_state(
          trace_id: (trace_id || Dex::Id.generate("tr_")).to_s,
          frames: Identity.actor_frames,
          event_context: nil
        )
        yield
      ensure
        restore_state(previous)
      end

      def ensure_started!(trace_id: nil)
        return false if active?

        state[:trace_id] = (trace_id || Dex::Id.generate("tr_")).to_s
        state[:frames].unshift(*Identity.actor_frames)
        true
      end

      def active?
        !trace_id.nil?
      end

      # trace_id: seeds the trace when this frame auto-starts one (so a
      # frame can continue an id carried by an event or wire payload).
      # Ignored when a trace is already active.
      def with_frame(frame, trace_id: nil)
        auto_started = ensure_started!(trace_id: trace_id)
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
        state[:event_context] = EventContext.from_event(event)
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
          event_context: EventContext.new(
            id: event_id&.to_s,
            trace_id: effective_trace_id,
            event_class: event_class,
            event_ancestry: Array(event_ancestry).compact.map(&:to_s).freeze
          )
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

      # Forensic actor history. The initiator is the first actor frame
      # (who started this trace); current_actor is the innermost (on whose
      # authority the most recent work ran). Neither confers authority —
      # that's Dex.principal / Dex.actor, read from the identity stack.
      def initiator
        state[:frames].find { |entry| entry.type == :actor }
      end

      def current_actor
        state[:frames].reverse_each.find { |entry| entry.type == :actor }
      end

      def current_event_id
        current_event_context&.id
      end

      def current_event_context
        context = state[:event_context]
        return context if context

        handler = state[:frames].reverse.find { |frame| frame.type == :handler && frame.event_id }
        return nil unless handler

        EventContext.new(
          id: handler.event_id,
          trace_id: trace_id,
          event_class: handler.event_class,
          event_ancestry: Array(handler.event_ancestry).dup.freeze
        )
      end

      def dump
        return nil unless active?

        data = {
          trace_id: trace_id,
          frames: state[:frames].map(&:to_h)
        }
        data[:event_context] = state[:event_context].to_h if state[:event_context]
        data
      end

      def restore(data)
        return yield unless data

        previous = dump_state
        set_state(
          trace_id: fetch_value(data, :trace_id)&.to_s,
          frames: build_frames(fetch_value(data, :frames)),
          event_context: EventContext.from_hash(fetch_value(data, :event_context))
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
          event_context: s[:event_context]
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

      def fetch_value(hash, key)
        hash[key] || hash[key.to_s]
      end
    end
  end
end
