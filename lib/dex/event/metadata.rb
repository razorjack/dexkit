# frozen_string_literal: true

module Dex
  class Event
    class Metadata
      attr_reader :id, :timestamp, :trace_id, :caused_by_id, :event_ancestry, :origin_service

      def initialize(id:, timestamp:, trace_id:, caused_by_id:, event_ancestry:, origin_service: nil)
        # Frozen copies: the event is frozen, but its metadata values would
        # otherwise stay mutable (event.id.replace, event.timestamp.localtime).
        @id = Dex::Deep.frozen_copy(id)
        @timestamp = timestamp.frozen? ? timestamp : timestamp.dup.freeze
        @trace_id = Dex::Deep.frozen_copy(trace_id)
        @caused_by_id = Dex::Deep.frozen_copy(caused_by_id)
        @event_ancestry = Dex::Deep.frozen_copy(event_ancestry)
        @origin_service = Dex::Deep.frozen_copy(origin_service)
        freeze
      end

      # Return a new frozen Metadata with overrides applied. Fields not
      # listed keep their current value.
      def with(**overrides)
        self.class.new(
          id: overrides.fetch(:id, @id),
          timestamp: overrides.fetch(:timestamp, @timestamp),
          trace_id: overrides.fetch(:trace_id, @trace_id),
          caused_by_id: overrides.fetch(:caused_by_id, @caused_by_id),
          event_ancestry: overrides.fetch(:event_ancestry, @event_ancestry),
          origin_service: overrides.fetch(:origin_service, @origin_service)
        )
      end

      def self.build
        id = Dex::Id.generate("ev_")
        trace_id = Dex::Trace.trace_id || Dex::Id.generate("tr_")
        current_event = Dex::Trace.current_event_context
        caused = current_event&.id
        ancestry = if current_event
          Array(current_event.event_ancestry) + [caused].compact
        else
          []
        end

        new(
          id: id,
          timestamp: Time.now.utc,
          trace_id: trace_id,
          caused_by_id: caused,
          event_ancestry: ancestry
        )
      end

      def as_json
        h = {
          "id" => @id,
          "timestamp" => @timestamp.iso8601(6),
          "trace_id" => @trace_id,
          "event_ancestry" => @event_ancestry
        }
        h["caused_by_id"] = @caused_by_id if @caused_by_id
        h["origin_service"] = @origin_service if @origin_service
        h
      end
    end
  end
end
