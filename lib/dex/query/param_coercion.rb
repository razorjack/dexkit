# frozen_string_literal: true

module Dex
  class Query
    module ParamCoercion
      # Looks up the per-prop coerce: hook, walking the superclass chain so
      # subclasses inherit coercions like every other Query declaration.
      def _coercion_for(name)
        return _coercions[name] if _coercions.key?(name)

        superclass.respond_to?(:_coercion_for) ? superclass._coercion_for(name) : nil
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

      def _register_coercion(name, coerce)
        if !coerce.nil? && !coerce.respond_to?(:call)
          raise ArgumentError, "Property :#{name} coerce: must respond to #call, got #{coerce.inspect}."
        end

        # Record even nil so a redeclared prop shadows an inherited coercion in
        # _coercion_for rather than walking up the superclass chain to it.
        _coercions[name.to_sym] = coerce
      end

      def _coercions
        @_coercions ||= {}
      end

      # Folds a separate direction param into the signed sort token. Honors an
      # explicit "-" already on the value; "desc" (case-insensitive) prepends
      # "-", anything else (including absent) leaves the bare ascending token.
      def _fold_sort_direction(sort_value, nested)
        return sort_value unless sort_value
        return sort_value if sort_value.start_with?("-")

        dir_key = sort_param
        return sort_value unless dir_key

        raw = nested[dir_key]
        return sort_value if raw.nil?

        (raw.to_s.strip.downcase == "desc") ? "-#{sort_value}" : sort_value
      end

      def _coerce_param(type, raw, coercion = nil)
        inner = type.is_a?(Literal::Types::NilableType) ? type.type : type

        if inner.is_a?(Literal::Types::ArrayType)
          # Rails index-keyed array params arrive as {"0" => "a", "1" => "b"}
          values = raw.is_a?(Hash) ? raw.values : Array(raw)
          values = values.reject { |v| v.is_a?(String) && v.empty? }
          return values.map { |v| _coerce_single(inner.type, v, coercion) }.compact
        end

        _coerce_single(inner, raw, coercion)
      end

      def _coerce_single(type, value, coercion = nil)
        _coerce_single!(type, value, coercion)
      rescue ArgumentError, TypeError
        nil
      end

      # Raising twin of _coerce_single: parse failures propagate so strict
      # boundaries (from_serialized) can convert them into typed
      # Dex::InvalidInput instead of silently dropping the value.
      def _coerce_single!(type, value, coercion = nil)
        return value unless value.is_a?(String)
        return coercion.call(value) if coercion

        base = _resolve_coercion_class(type)
        return value unless base

        case base.name
        when "Integer"
          Integer(value, 10)
        when "Float"
          Float(value)
        when "Symbol"
          value.to_sym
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
      end

      def _resolve_coercion_class(type)
        return type if type.is_a?(Class)
        return _resolve_coercion_class(type.type) if type.respond_to?(:type)

        nil
      end

      # Strict coercion for from_serialized: no Rails index-keyed array
      # normalization, no blank-string dropping, and parse failures raise
      # Dex::InvalidInput (path and expected type, never the value).
      def _coerce_serialized_param(name, type, raw)
        coercion = _coercion_for(name)
        inner = type.is_a?(Literal::Types::NilableType) ? type.type : type

        if inner.is_a?(Literal::Types::ArrayType)
          unless raw.is_a?(Array)
            _raise_invalid_query_value(name, type)
          end

          raw.each_with_index.map do |value, index|
            _coerce_serialized_single(name, inner.type, type, value, coercion, "$.#{name}[#{index}]")
          end
        else
          _coerce_serialized_single(name, inner, type, raw, coercion, "$.#{name}")
        end
      end

      def _coerce_serialized_single(name, type, declared_type, value, coercion, path)
        _coerce_single!(type, value, coercion)
      rescue ArgumentError, TypeError
        _raise_invalid_query_value(name, declared_type, path: path)
      end

      def _raise_invalid_query_value(name, declared_type, path: "$.#{name}")
        expected = Dex::TypeSerializer.to_string(declared_type)
        raise Dex::InvalidInput.new(
          "#{self.name || self} received an invalid value for :#{name}. Expected #{expected}.",
          path: path, expected: expected
        )
      end
    end
  end
end
