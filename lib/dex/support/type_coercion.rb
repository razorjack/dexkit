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

      # Execute with a string- or symbol-keyed hash of params. Coerces
      # values according to declared prop types for keys that are present,
      # then calls `.call`. Missing keys are left out so ambient context
      # injection and prop defaults still apply. Unknown keys raise
      # ArgumentError. Returns Ok/Err.
      #
      # A first-class public entry point for "execute from JSON" consumers:
      # queues, webhooks, replay-from-log, generic admin tooling.
      def call_serialized(hash)
        call(**_coerce_present_serialized(hash))
      end

      # Strict twin of call_serialized: returns the raw value or raises
      # Dex::Error, mirroring the call / call! duality. Same coercion and
      # unknown-key rules as call_serialized.
      def call_serialized!(hash)
        call!(**_coerce_present_serialized(hash))
      end

      private

      def _find_ref_type(type)
        return type if type.is_a?(Dex::RefType)

        if type.respond_to?(:type)
          inner = type.type
          return inner if inner.is_a?(Dex::RefType)
        end
        nil
      end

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

        ref = _find_ref_type(type)
        return ref.coerce(value) if ref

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

        ref = _find_ref_type(type)
        if ref
          serialized_id = value.id
          return serialized_id.respond_to?(:as_json) ? serialized_id.as_json : serialized_id
        end

        value.respond_to?(:as_json) ? value.as_json : value
      end

      def _coerce_serialized_hash(hash)
        return hash.transform_keys(&:to_sym) unless respond_to?(:literal_properties)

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
        Dex::RefType.ref?(type) &&
          respond_to?(:_resolver_coerced_refs?, true) && _resolver_coerced_refs?
      end

      # Strict variant of _coerce_serialized_hash used by the public
      # call_serialized entry point. Keys not present in the input are
      # skipped (so ambient context injection and prop defaults still
      # apply); everything else is defended through Dex::Input: unknown
      # keys, duplicate String/Symbol keys, and non-String/Symbol key
      # objects raise Dex::InvalidInput, as do values the declared type
      # cannot parse (value-blind — the input value is never echoed).
      def _coerce_present_serialized(hash)
        unless respond_to?(:literal_properties)
          return Dex::Input.prepare(self, hash, projection: [], values: :raw)
        end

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
          "#{name || self} received an invalid value for :#{prop.name}. Expected #{expected}.",
          path: "$.#{prop.name}", expected: expected
        )
      end
    end

    def props_to_h
      _props_as_json
    end

    def _props_as_json
      return {} unless self.class.respond_to?(:literal_properties)

      result = {}
      self.class.literal_properties.each do |prop|
        value = public_send(prop.name)
        result[prop.name.to_s] = self.class.send(:_serialize_value, prop.type, value)
      end
      result
    end
  end
end
