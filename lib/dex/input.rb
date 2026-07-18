# frozen_string_literal: true

module Dex
  # Strict input preparation, separate from execution. Where kwargs trust
  # the caller, Input.prepare defends a boundary: strict key normalization,
  # String/Symbol duplicate detection, key-type checks, unknown-key
  # rejection, and typed value-blind failures — with no coercion side
  # effects. Record IDs stay IDs, nothing is loaded, nothing executes.
  #
  # All failures raise Dex::InvalidInput carrying the path and expected
  # type, never the value.
  module Input
    DEFAULT_MAX_OFFSET = 10_000

    class << self
      # Returns a symbol-keyed hash containing only keys named in
      # projection (an Array of Symbols). values: :strict normalizes every
      # value through Dex::Wire::Strict (JSON-primitive data only);
      # values: :raw passes values through untouched for boundaries that
      # coerce afterwards.
      def prepare(source, hash, projection:, values: :strict)
        unless %i[strict raw].include?(values)
          raise ArgumentError, "values: must be :strict or :raw, got #{values.inspect}"
        end

        unless hash.is_a?(Hash)
          raise InvalidInput.new(
            "#{label(source)} expects a Hash of params, got #{hash.class}.",
            path: "$"
          )
        end

        allowed = projection.to_h { |name| [name.to_s, name] }
        result = {}
        seen = {}

        hash.each do |key, value|
          string_key = normalize_key!(source, key)
          detect_duplicate!(source, string_key, seen)
          name = allowed[string_key]
          unless name
            raise InvalidInput.new(
              "#{label(source)} received unknown key #{string_key.inspect}. " \
              "Allowed keys: #{projection.map(&:inspect).join(", ")}.",
              path: "$.#{string_key}"
            )
          end

          result[name] = (values == :strict) ? strict_value(source, string_key, value) : value
        end

        result
      end

      # Validates external limit/offset values against declared bounds.
      # limit: is both the default and (unless max_limit: raises it) the
      # maximum page size. Returns { limit:, offset: }.
      def pagination(default_limit:, limit: nil, offset: nil, max_limit: nil, max_offset: DEFAULT_MAX_OFFSET)
        max_limit ||= default_limit

        effective_limit = integer_param(:limit, limit) || default_limit
        unless (1..max_limit).cover?(effective_limit)
          raise InvalidInput.new(
            "limit must be between 1 and #{max_limit}.",
            path: "$.limit", expected: "Integer in 1..#{max_limit}"
          )
        end

        effective_offset = integer_param(:offset, offset) || 0
        unless (0..max_offset).cover?(effective_offset)
          raise InvalidInput.new(
            "offset must be between 0 and #{max_offset}.",
            path: "$.offset", expected: "Integer in 0..#{max_offset}"
          )
        end

        { limit: effective_limit, offset: effective_offset }
      end

      private

      def label(source)
        return source if source.is_a?(String)

        source.name || source.to_s
      end

      def normalize_key!(source, key)
        unless key.is_a?(String) || key.is_a?(Symbol)
          raise InvalidInput.new(
            "#{label(source)} received a #{key.class} key. Keys must be Strings or Symbols.",
            path: "$"
          )
        end

        key.to_s
      end

      def detect_duplicate!(source, string_key, seen)
        if seen.key?(string_key)
          raise InvalidInput.new(
            "#{label(source)} received #{string_key.inspect} as both a String and a Symbol key. " \
            "Remove one of the colliding keys.",
            path: "$.#{string_key}"
          )
        end

        seen[string_key] = true
      end

      def strict_value(source, string_key, value)
        Dex::Wire::Strict.call(value)
      rescue Dex::Wire::UnsafeValue => e
        rebased = "$.#{string_key}#{e.path.delete_prefix("$")}"
        reason = e.message.sub(/ \(at .*\)\z/, "")
        raise InvalidInput.new(
          "#{label(source)} received an unsafe value for #{string_key.inspect}: #{reason} (at #{rebased}).",
          path: rebased
        )
      end

      def integer_param(name, raw)
        case raw
        when nil then nil
        when Integer then raw
        when String
          unless raw.match?(/\A-?\d+\z/)
            raise InvalidInput.new(
              "#{name} must be an Integer.", path: "$.#{name}", expected: "Integer"
            )
          end

          Integer(raw, 10)
        else
          raise InvalidInput.new(
            "#{name} must be an Integer, got #{raw.class}.", path: "$.#{name}", expected: "Integer"
          )
        end
      end
    end
  end
end
