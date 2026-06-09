# frozen_string_literal: true

module Dex
  # Lightweight pub/sub notification bus for dexkit activity.
  #
  # Subscribers see operation, event, and handler lifecycle notifications
  # with zero cost when nobody is listening. Consumers include custom
  # loggers, metrics exporters, OpenTelemetry bridges, debug overlays,
  # and any other observer that wants to watch dexkit without reaching
  # into its internals.
  #
  # Subscribers are fired synchronously in registration order. A raising
  # subscriber crashes the surrounding operation. That's deliberate, so
  # misbehaving observers are loud, not silent. Wrap in rescue in the
  # subscriber block if you want graceful degradation.
  module Instrumentation
    @subscribers = {}
    @catch_all = []
    @mutex = Mutex.new

    class << self
      def subscribe(*events, &block)
        raise ArgumentError, "Dex::Instrumentation.subscribe requires a block" unless block
        raise ArgumentError, "Dex::Instrumentation.subscribe requires at least one event name" if events.empty?

        @mutex.synchronize do
          events.each { |e| (@subscribers[e] ||= []) << block }
        end
        block
      end

      def subscribe_all(&block)
        raise ArgumentError, "Dex::Instrumentation.subscribe_all requires a block" unless block

        @mutex.synchronize { @catch_all << block }
        block
      end

      def notify(event, **payload)
        subs, catch_all = @mutex.synchronize { [@subscribers[event]&.dup, @catch_all.dup] }
        return if (subs.nil? || subs.empty?) && catch_all.empty?

        subs&.each { |s| s.call(event, payload) }
        catch_all.each { |s| s.call(event, payload) }
        nil
      end

      # True when at least one subscriber would see one of the given events.
      # Hot paths use this to skip payload construction entirely when nobody
      # is listening.
      def interested?(*events)
        @mutex.synchronize do
          return true unless @catch_all.empty?

          events.any? { |e| @subscribers[e]&.any? }
        end
      end

      # Remove a previously registered subscriber. Pass the block returned
      # by `subscribe` / `subscribe_all`. Safe no-op if already removed.
      def unsubscribe(block)
        return unless block

        @mutex.synchronize do
          @subscribers.each_value { |subs| subs.delete(block) }
          @catch_all.delete(block)
        end
        nil
      end

      def clear!
        @mutex.synchronize do
          @subscribers = {}
          @catch_all = []
        end
      end

      # Wrap a block with start/finish lifecycle notifications and outcome
      # capture. Returns the block's value on success and re-raises any
      # exception after notifying. Yields nothing; callers don't see the
      # wrapping ceremony.
      #
      #   Dex::Instrumentation.lifecycle(
      #     start_event: :operation_started,
      #     finish_event: :operation_finished,
      #     source: self.class,
      #     start_payload: { class: self.class, execution_id: ctx.id, ... },
      #     finish_payload: -> { { class: self.class, execution_id: ctx.id, ... } }
      #   ) do
      #     pipeline.execute(ctx) { perform }
      #   end
      #
      # Contract:
      # - `source:` is passed to Dex::Ok / Dex::Err so callers keep their
      #   wrap-identity on the outcome payload.
      # - `start_payload:` is a static hash, notified once before the block
      #   runs.
      # - `finish_payload:` is a lambda evaluated at finish time (after the
      #   block returns or raises) so it can close over mutable state
      #   populated during the run (ctx.trace_id, for instance).
      # - Dex::Error from the block is captured as Dex::Err and re-raised.
      # - StandardError is captured as the raw Exception and re-raised.
      # - Signals / fatal errors (outside StandardError) propagate uncaught;
      #   outcome stays nil and the finish notification is skipped so
      #   subscribers don't see a phantom completion.
      # - A raising start-event subscriber prevents the block from running
      #   AND prevents a paired finish notification.
      def lifecycle(start_event:, finish_event:, source:, start_payload:, finish_payload:)
        started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        notify(start_event, **start_payload)
        started_notified = true

        outcome = nil
        begin
          result = yield
          outcome = Dex::Ok.new(result, source: source)
          result
        rescue Dex::Error => e
          outcome = Dex::Err.new(e, source: source)
          raise
        rescue => e
          outcome = e
          raise
        end
      ensure
        if started_notified && outcome
          duration_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round(3)
          notify(finish_event,
            outcome: outcome,
            duration_ms: duration_ms,
            **finish_payload.call)
        end
      end
    end
  end
end
