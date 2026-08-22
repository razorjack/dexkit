# frozen_string_literal: true

module Dex
  class Webhook
    # The immutable normalized snapshot persisted with the claim: the
    # parsed payload (strict JSON projection), route value, delivery
    # metadata, allowlisted headers, and — for custom actors only — the
    # reduced {type, id} lookup data. The worker re-extracts props from
    # the payload against the current contract, so no serialized props are
    # stored — the payload is the sole source of truth on redrive.
    module Snapshot
      VERSION = 1

      module_function

      def encode(payload:, route_value:, headers:, actor_descriptor:,
        custom_actor:, received_at:)
        snapshot = {
          "v" => VERSION,
          "payload" => Dex::Wire::Strict.call(payload),
          "route" => route_value,
          "headers" => Dex::Wire::Strict.call(headers.to_h),
          "received_at" => received_at.utc.iso8601(6)
        }
        if custom_actor
          reduced = { "type" => actor_descriptor[:type] }
          reduced["id"] = actor_descriptor[:id] if actor_descriptor[:id]
          snapshot["actor"] = reduced
        end
        trace = Dex::Trace.dump
        snapshot["trace"] = Dex::Wire::Sanitizer.call(trace) if trace
        snapshot
      end

      def payload(snapshot)
        Dex::HashAccess.fetch(snapshot || {}, :payload)
      end

      # The worker-side payload: a deep-frozen copy, so perform sees the
      # same immutable surface in async mode as inline (and cannot dirty
      # the store record's in-memory snapshot).
      def frozen_payload(snapshot)
        deep_freeze(deep_dup(payload(snapshot)))
      end

      def deep_dup(value)
        case value
        when Hash then value.each_with_object({}) { |(k, v), h| h[k] = deep_dup(v) }
        when Array then value.map { |v| deep_dup(v) }
        when String then value.dup
        else value
        end
      end

      def deep_freeze(value)
        case value
        when Hash then value.each_value { |nested| deep_freeze(nested) }
        when Array then value.each { |nested| deep_freeze(nested) }
        end
        value.freeze
      end

      def received_at(snapshot)
        value = Dex::HashAccess.fetch(snapshot || {}, :received_at)
        value ? Time.parse(value).utc : nil
      end

      def headers(snapshot)
        Dex::HashAccess.fetch(snapshot || {}, :headers) || {}
      end

      def actor(snapshot)
        Dex::HashAccess.fetch(snapshot || {}, :actor)
      end

      def trace(snapshot)
        Dex::HashAccess.fetch(snapshot || {}, :trace)
      end

      def route(snapshot)
        Dex::HashAccess.fetch(snapshot || {}, :route)
      end
    end
  end
end
