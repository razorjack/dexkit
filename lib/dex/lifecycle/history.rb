# frozen_string_literal: true

module Dex
  class Lifecycle
    # Canonical history entry construction, shared by the transition runner,
    # the seed hook, and the update_all primitive. Entries are string-keyed
    # all the way down so an entry read back before save looks exactly like
    # one read back after a JSON round-trip.
    module History
      module_function

      def entry(state:, via: nil, meta: nil)
        result = { "state" => state.to_s }
        result["via"] = via.to_s if via
        result["at"] = Time.now.utc.iso8601(6)
        result["meta"] = deep_stringify(meta) if meta && !meta.empty?

        if Dex::Trace.active?
          trace = Dex::Trace.current.map { |frame| deep_stringify(frame.to_h) }
          result["trace"] = trace unless trace.empty?
        end

        result
      end

      def deep_stringify(value)
        case value
        when Hash then value.each_with_object({}) { |(k, v), h| h[k.to_s] = deep_stringify(v) }
        when Array then value.map { |v| deep_stringify(v) }
        when Symbol then value.to_s
        else value
        end
      end
    end
  end
end
