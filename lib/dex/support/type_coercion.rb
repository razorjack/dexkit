# frozen_string_literal: true

module Dex
  module TypeCoercion
    extend Dex::Concern

    # The one shared String → scalar boundary parser. Query's from_params /
    # from_serialized and Webhook prop extraction all coerce serialized
    # string values through this table, so "4999" becomes an Integer the
    # same way everywhere. Parse failures raise (ArgumentError/TypeError);
    # the caller classifies them for its own boundary.
    def self.parse_scalar(base_class, value)
      case base_class&.name
      when "Integer" then Integer(value, 10)
      when "Float" then Float(value)
      when "Symbol" then value.to_sym
      when "Date" then Date.parse(value)
      when "Time" then Time.parse(value)
      when "DateTime" then DateTime.parse(value)
      when "BigDecimal" then BigDecimal(value)
      else value
      end
    end

    module ClassMethods
      def _serialized_coercions
        @_serialized_coercions ||= {
          Time => ->(v) { v.is_a?(String) ? Time.parse(v) : v },
          Symbol => ->(v) { v.is_a?(String) ? v.to_sym : v }
        }.tap do |h|
          h[Date] = ->(v) { v.is_a?(String) ? Date.parse(v) : v } if defined?(Date)
          h[DateTime] = ->(v) { v.is_a?(String) ? DateTime.parse(v) : v } if defined?(DateTime)
          h[BigDecimal] = ->(v) { v.is_a?(String) ? BigDecimal(v) : v } if defined?(BigDecimal)
        end.freeze
      end

      private

      def _resolve_base_class(type)
        return type.model_class if type.is_a?(Dex::RefType)
        return _resolve_base_class(type.type) if type.respond_to?(:type)

        type if type.is_a?(Class)
      end

      def _coerce_value(type, value)
        return value unless value

        if type.is_a?(Literal::Types::ArrayType)
          return value.map { |v| _coerce_value(type.type, v) } if value.is_a?(Array)

          return value
        end

        return _coerce_value(type.type, value) if type.is_a?(Literal::Types::NilableType)

        return type.coerce(value) if type.is_a?(Dex::RefType)

        base = _resolve_base_class(type)
        coercion = _serialized_coercions[base]
        coercion ? coercion.call(value) : value
      end

      def _serialize_value(type, value)
        return value unless value

        if type.is_a?(Literal::Types::ArrayType) && value.is_a?(Array)
          return value.map { |v| _serialize_value(type.type, v) }
        end

        return _serialize_value(type.type, value) if type.is_a?(Literal::Types::NilableType)

        if type.is_a?(Dex::RefType)
          serialized_id = value.id
          return serialized_id.respond_to?(:as_json) ? serialized_id.as_json : serialized_id
        end

        scalar = _serialize_scalar(type, value)
        return scalar unless scalar.nil?

        value.respond_to?(:as_json) ? value.as_json : value
      end

      # Explicit forms for the classes _serialized_coercions parses back.
      # Times keep nanoseconds (as_json keeps milliseconds) and BigDecimal
      # keeps non-finite values (as_json turns them into nil). nil means
      # "no explicit form", so the caller falls back to as_json.
      def _serialize_scalar(type, value)
        return unless type.is_a?(Class)

        if type == Time || (defined?(DateTime) && type == DateTime)
          value.iso8601(9) if value.respond_to?(:iso8601)
        elsif defined?(Date) && type == Date
          value.iso8601 if value.is_a?(Date)
        elsif defined?(BigDecimal) && type == BigDecimal
          value.to_s("F") if value.is_a?(BigDecimal)
        elsif type == Symbol
          value.to_s if value.is_a?(Symbol)
        end
      end

      def _coerce_serialized_hash(hash)
        result = {}
        literal_properties.each do |prop|
          name = prop.name
          raw = hash.key?(name) ? hash[name] : hash[name.to_s]
          result[name] = _input_ref?(prop.type) ? raw : _coerce_value(prop.type, raw)
        end
        result
      end

      # On classes with resolver-coerced refs (Operation), input ref
      # values stay raw IDs here — the prop coercion block resolves them
      # (scoped refs through the principal's scope). Coercing at this
      # layer would be a context-free global find: an unscoped load and
      # an existence oracle. Result decoding (ResultCoder) still coerces
      # refs via _coerce_value — outcomes are not input.
      def _input_ref?(type)
        Dex::RefType.ref?(type) && _resolver_coerced_refs?
      end

      # Strict variant of _coerce_serialized_hash used by call_serialized
      # (Executable::Callable) and Kiosk dispatch. Keys not present in the input are
      # skipped (so ambient context injection and prop defaults still
      # apply); everything else is defended through Dex::Input: unknown
      # keys, duplicate String/Symbol keys, and non-String/Symbol key
      # objects raise Dex::InvalidInput, as do values the declared type
      # cannot parse (value-blind — the input value is never echoed).
      def _coerce_present_serialized(hash)
        projection = literal_properties.map(&:name)
        prepared = Dex::Input.prepare(self, hash, projection: projection, values: :raw)

        result = {}
        literal_properties.each do |prop|
          next unless prepared.key?(prop.name)

          result[prop.name] = _coerce_serialized_input(prop, prepared[prop.name])
        end
        result
      end

      def _coerce_serialized_input(prop, raw)
        return raw if _input_ref?(prop.type)

        _coerce_value(prop.type, raw)
      rescue Dex::InvalidInput
        raise
      rescue ArgumentError, TypeError
        expected = Dex::TypeSerializer.to_string(prop.type)
        raise Dex::InvalidInput.new(
          "#{Dex.label(self)} received an invalid value for :#{prop.name}. Expected #{expected}.",
          path: "$.#{prop.name}", expected: expected
        )
      end
    end

    # The props as a JSON-safe, String-keyed hash: refs become IDs and
    # other values go through as_json. Async payloads, event payloads,
    # and persistence all use this shape.
    def props_to_h
      result = {}
      self.class.literal_properties.each do |prop|
        value = PropsSetup.read(self, prop)
        result[prop.name.to_s] = self.class.send(:_serialize_value, prop.type, value)
      end
      result
    end
  end
end
