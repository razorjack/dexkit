# frozen_string_literal: true

module Dex
  module TypeCoercion
    extend Dex::Concern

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
          result[name] = _coerce_value(prop.type, raw)
        end
        result
      end

      # Variant of _coerce_serialized_hash that skips keys not present in the
      # input (so ambient context injection and prop defaults still apply)
      # and raises on keys that do not match any declared prop. Used by the
      # public call_serialized entry point. Malformed input fails loudly
      # rather than silently dropping typos or stale fields.
      def _coerce_present_serialized(hash)
        unless hash.is_a?(Hash)
          raise ArgumentError,
            "#{name || self}.call_serialized expects a Hash, got #{hash.inspect} (#{hash.class})"
        end

        return hash.transform_keys(&:to_sym) unless respond_to?(:literal_properties)

        declared = literal_properties.map(&:name)
        declared_set = declared.to_set

        unknown = hash.each_key.reject do |key|
          declared_set.include?(key.is_a?(Symbol) ? key : key.to_sym)
        end

        unless unknown.empty?
          raise ArgumentError,
            "#{name || self} call_serialized received unknown keys: " \
            "#{unknown.map(&:inspect).join(", ")}. " \
            "Declared props: #{declared.map(&:inspect).join(", ")}."
        end

        result = {}
        literal_properties.each do |prop|
          pname = prop.name
          if hash.key?(pname)
            result[pname] = _coerce_value(prop.type, hash[pname])
          elsif hash.key?(pname.to_s)
            result[pname] = _coerce_value(prop.type, hash[pname.to_s])
          end
        end
        result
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
