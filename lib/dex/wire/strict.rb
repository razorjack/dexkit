# frozen_string_literal: true

module Dex
  module Wire
    # Raised by Dex::Wire::Strict when a value cannot safely cross a
    # strict serialization boundary. Carries the path to the offending
    # value so callers can name it without echoing the value itself.
    class UnsafeValue < StandardError
      attr_reader :path

      def initialize(message, path:)
        @path = path
        super("#{message} (at #{path})")
      end
    end

    # Strict JSON projection. Where Wire::Sanitizer coerces anything into
    # a JSON-safe shape (fine for telemetry), Strict refuses everything
    # that is not already primitive data: no models, no Time/Date/BigDecimal,
    # no NaN/Infinity, no duplicate keys after stringification, no cycles,
    # no unbounded depth. Symbols are the one deliberate normalization —
    # they become Strings, keys and values alike.
    #
    # Returns the normalized value (String keys throughout). Raises
    # Dex::Wire::UnsafeValue naming the path on any violation.
    module Strict
      MAX_DEPTH = 64

      class << self
        def call(value)
          normalize(value, path: "$", depth: 0, seen: {})
        end

        private

        def normalize(value, path:, depth:, seen:) # rubocop:disable Metrics/MethodLength
          if depth > MAX_DEPTH
            raise UnsafeValue.new(
              "Value nests deeper than #{MAX_DEPTH} levels. " \
              "Flatten the structure before crossing a strict boundary", path: path
            )
          end

          case value
          when NilClass, TrueClass, FalseClass, String, Integer then value
          when Symbol then value.to_s
          when Float then normalize_float(value, path: path)
          when Hash then guard_cycle(value, path, seen) { normalize_hash(value, path: path, depth: depth, seen: seen) }
          when Array then guard_cycle(value, path, seen) { normalize_array(value, path: path, depth: depth, seen: seen) }
          else reject(value, path: path)
          end
        end

        def normalize_float(value, path:)
          return value if value.finite?

          raise UnsafeValue.new(
            "#{value.infinite? ? "Infinite" : "NaN"} Float values are not JSON-safe. " \
            "Replace it with nil or a finite number", path: path
          )
        end

        def normalize_hash(value, path:, depth:, seen:)
          value.each_with_object({}) do |(key, nested), result|
            unless key.is_a?(String) || key.is_a?(Symbol)
              raise UnsafeValue.new(
                "Hash key #{key.inspect} (#{key.class}) is not a String or Symbol. " \
                "Strict boundaries require String or Symbol keys", path: path
              )
            end

            string_key = key.to_s
            if result.key?(string_key)
              raise UnsafeValue.new(
                "Duplicate key #{string_key.inspect} after String/Symbol normalization. " \
                "Remove one of the colliding keys", path: path
              )
            end

            result[string_key] = normalize(nested, path: "#{path}.#{string_key}", depth: depth + 1, seen: seen)
          end
        end

        def normalize_array(value, path:, depth:, seen:)
          value.each_with_index.map do |nested, index|
            normalize(nested, path: "#{path}[#{index}]", depth: depth + 1, seen: seen)
          end
        end

        def guard_cycle(container, path, seen)
          if seen.key?(container.object_id)
            raise UnsafeValue.new(
              "Circular reference detected. Strict boundaries require acyclic data", path: path
            )
          end

          seen[container.object_id] = true
          begin
            yield
          ensure
            seen.delete(container.object_id)
          end
        end

        def reject(value, path:)
          hint =
            if value.is_a?(Time) || (defined?(Date) && value.is_a?(Date))
              "Convert it to a String first (e.g. value.iso8601)"
            elsif defined?(BigDecimal) && value.is_a?(BigDecimal)
              "Convert it to a String (value.to_s) or Float (value.to_f) first"
            else
              "Serialize it to primitive data (nil, true/false, String, Symbol, " \
                "Integer, finite Float, Hash, Array) before crossing the boundary"
            end

          raise UnsafeValue.new("#{value.class} values are not allowed. #{hint}", path: path)
        end
      end
    end
  end
end
