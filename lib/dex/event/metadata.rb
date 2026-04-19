# frozen_string_literal: true

module Dex
  class Event
    class Metadata
      attr_reader :id, :timestamp, :trace_id, :caused_by_id, :event_ancestry, :origin_service

      def initialize(id:, timestamp:, trace_id:, caused_by_id:, event_ancestry:, origin_service: nil)
        @id = id
        @timestamp = timestamp
        @trace_id = trace_id
        @caused_by_id = caused_by_id
        # Freeze the ancestry array so a caller-owned array can't be mutated
        # after an event has been reconstructed. The event itself is frozen
        # but its ivars (including this Array) would otherwise remain mutable.
        @event_ancestry = event_ancestry.is_a?(Array) ? event_ancestry.dup.freeze : event_ancestry
        @origin_service = origin_service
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
