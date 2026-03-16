# frozen_string_literal: true

module Dex
  module Trace
    class EventContext < Data.define(:id, :trace_id, :event_class, :event_ancestry)
      def self.from_event(event)
        new(
          id: event.id.to_s,
          trace_id: event.trace_id.to_s,
          event_class: event.class.name,
          event_ancestry: Array(event.metadata.event_ancestry).compact.map(&:to_s).freeze
        )
      end

      def self.from_hash(hash)
        return nil unless hash

        id = hash[:id] || hash["id"]
        trace_id = hash[:trace_id] || hash["trace_id"]
        event_class = hash[:event_class] || hash["event_class"]
        event_ancestry = hash[:event_ancestry] || hash["event_ancestry"]

        new(
          id: id&.to_s,
          trace_id: trace_id&.to_s,
          event_class: event_class,
          event_ancestry: Array(event_ancestry).compact.map(&:to_s).freeze
        )
      end
    end
  end
end
