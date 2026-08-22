# frozen_string_literal: true

module Dex
  class Webhook
    # Typed extraction from the parsed foreign document: prop paths (at:),
    # boundary coercion, per-prop coerce: hooks, and Literal type checks.
    # Every failure raises Dex::InvalidInput — value-blind, carrying the
    # class, prop, path, and expected type, never the offending value.
    module Extraction
      # Returned by extract_prop when an absent path should fall through
      # to the prop's declared Literal default instead of a value.
      OMIT = Object.new.freeze

      module_function

      # Normalizes an at: declaration into an Array of segments (String
      # hash keys and Integer array indexes). Raises ArgumentError at
      # declaration time for anything unparseable.
      def normalize_path(prop_name, at)
        case at
        when nil
          [prop_name.to_s]
        when String
          normalize_string_path(prop_name, at)
        when Array
          normalize_array_path(prop_name, at)
        else
          raise ArgumentError,
            "Property :#{prop_name} at: must be a String path (\"data.object.id\") or an " \
            "Array of segments ([\"data\", \"lines\", 0, \"id\"]), got #{at.inspect}."
        end
      end

      def normalize_string_path(prop_name, at)
        if at.strip.empty?
          raise ArgumentError, "Property :#{prop_name} at: must not be blank."
        end

        segments = at.split(".", -1)
        if segments.any?(&:empty?)
          raise ArgumentError,
            "Property :#{prop_name} at: #{at.inspect} contains an empty segment. " \
            "Use the Array form for keys that contain dots."
        end

        segments.map { |segment| segment.match?(/\A\d+\z/) ? Integer(segment, 10) : segment }
      end

      def normalize_array_path(prop_name, at)
        raise ArgumentError, "Property :#{prop_name} at: must not be an empty Array." if at.empty?

        at.map do |segment|
          case segment
          when String, Symbol
            value = segment.to_s
            raise ArgumentError, "Property :#{prop_name} at: contains a blank segment." if value.empty?

            value
          when Integer
            segment
          else
            raise ArgumentError,
              "Property :#{prop_name} at: segments must be Strings/Symbols (hash keys) or " \
              "Integers (array indexes), got #{segment.inspect} (#{segment.class})."
          end
        end
      end

      # Extracts and validates every declared prop from the parsed payload.
      # Returns a Symbol-keyed Hash ready for the Literal initializer.
      def extract(klass, payload)
        return {} unless klass.respond_to?(:literal_properties)

        klass.literal_properties.each_with_object({}) do |prop, result|
          value = extract_prop(klass, prop, payload)
          result[prop.name] = value unless value.equal?(OMIT)
        end
      end

      def extract_prop(klass, prop, payload)
        segments = klass._webhook_prop_path(prop.name)
        value, found = dig(payload, segments)

        if !found || value.nil?
          # A declared default owns the missing case — omit the key so the
          # Literal initializer applies it. An explicit null on an optional
          # prop is the provider's value and stays nil; a missing optional
          # path falls through to the default first.
          return OMIT if prop.default? && !found
          return nil if klass.send(:_prop_optional?, prop.name)
          return OMIT if prop.default?

          raise Dex::InvalidInput.new(
            "#{label(klass)} requires prop :#{prop.name} at #{render_path(segments)}, " \
            "but the payload has no value there.",
            path: render_path(segments), expected: Dex::TypeSerializer.to_string(prop.type)
          )
        end

        value = coerce(klass, prop, segments, value)
        check_type!(klass, prop, segments, value)
        value
      end

      # Returns [value, found]. Strict addressing: String segments only
      # enter Hashes, Integer segments only index Arrays — a numeric hash
      # key needs the Array path form, exactly as declared.
      def dig(node, segments)
        segments.each do |segment|
          case segment
          when String
            return [nil, false] unless node.is_a?(Hash) && node.key?(segment)

            node = node[segment]
          when Integer
            return [nil, false] unless node.is_a?(Array) && segment < node.length

            node = node[segment]
          end
        end
        [node, true]
      end

      def coerce(klass, prop, segments, value)
        coercion = klass._webhook_prop_coercion(prop.name)
        begin
          if coercion
            coercion.call(value)
          else
            boundary_coerce(prop.type, value)
          end
        rescue
          # Any failure while coercing untrusted input is :malformed —
          # coerce: blocks raise whatever their parser raises
          # (JSON::ParserError, Date::Error, ...), and the value-blind
          # contract must hold for all of them: a raw parser exception on
          # the receipt would echo payload values and turn a permanently
          # bad payload into an endlessly retried 500.
          raise Dex::InvalidInput.new(
            "#{label(klass)} could not coerce prop :#{prop.name} at #{render_path(segments)}. " \
            "Expected #{Dex::TypeSerializer.to_string(prop.type)}.",
            path: render_path(segments), expected: Dex::TypeSerializer.to_string(prop.type)
          )
        end
      end

      # Serialized-boundary coercion for values that arrive as Strings
      # (form bodies, JSON string timestamps): the shared scalar table,
      # applied through Nilable/Array wrappers.
      def boundary_coerce(type, value)
        case type
        when Literal::Types::NilableType
          boundary_coerce(type.type, value)
        when Literal::Types::ArrayType
          value.is_a?(Array) ? value.map { |v| boundary_coerce(type.type, v) } : value
        else
          return value unless value.is_a?(String)

          Dex::TypeCoercion.parse_scalar(scalar_class(type), value)
        end
      end

      def scalar_class(type)
        return type if type.is_a?(Class)
        return scalar_class(type.type) if type.respond_to?(:type)

        nil
      end

      def check_type!(klass, prop, segments, value)
        return if prop.type === value

        raise Dex::InvalidInput.new(
          "#{label(klass)} prop :#{prop.name} at #{render_path(segments)} does not match its " \
          "declared type. Expected #{Dex::TypeSerializer.to_string(prop.type)}.",
          path: render_path(segments), expected: Dex::TypeSerializer.to_string(prop.type)
        )
      end

      def render_path(segments)
        segments.reduce(+"$") do |path, segment|
          path << (segment.is_a?(Integer) ? "[#{segment}]" : ".#{segment}")
        end
      end

      def label(klass)
        klass.name || klass.superclass&.name || "Dex::Webhook"
      end
    end
  end
end
