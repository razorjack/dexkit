# frozen_string_literal: true

module Dex
  class Query
    module ParamCoercion
      def _prop_optional?(name)
        return false unless respond_to?(:literal_properties)

        prop = literal_properties.find { |p| p.name == name }
        prop&.type.is_a?(Literal::Types::NilableType) || false
      end

      private

      def _extract_nested_params(params, pk)
        hash = if params.respond_to?(:to_unsafe_h)
          params.to_unsafe_h
        elsif params.is_a?(Hash)
          params
        else
          {}
        end

        nested = hash[pk] || hash[pk.to_sym] || hash
        nested = nested.to_unsafe_h if nested.respond_to?(:to_unsafe_h)
        return {} unless nested.is_a?(Hash)

        nested.transform_keys(&:to_sym)
      end

      def _ref_type?(type)
        return true if type.is_a?(Dex::RefType)
        return _ref_type?(type.type) if type.respond_to?(:type)

        false
      end

      def _coerce_param(type, raw)
        inner = type.is_a?(Literal::Types::NilableType) ? type.type : type

        if inner.is_a?(Literal::Types::ArrayType)
          values = Array(raw)
          values = values.reject { |v| v.is_a?(String) && v.empty? }
          return values.map { |v| _coerce_single(inner.type, v) }.compact
        end

        _coerce_single(inner, raw)
      end

      def _coerce_single(type, value)
        return value unless value.is_a?(String)

        base = _resolve_coercion_class(type)
        return value unless base

        case base.name
        when "Integer"
          Integer(value, 10)
        when "Float"
          Float(value)
        when "Date"
          Date.parse(value)
        when "Time"
          Time.parse(value)
        when "DateTime"
          DateTime.parse(value)
        when "BigDecimal"
          BigDecimal(value)
        else
          value
        end
      rescue ArgumentError, TypeError
        nil
      end

      def _resolve_coercion_class(type)
        return type if type.is_a?(Class)
        return _resolve_coercion_class(type.type) if type.respond_to?(:type)

        nil
      end
    end
  end
end
