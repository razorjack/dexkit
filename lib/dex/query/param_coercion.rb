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

      def _validate_coercion!(name, coerce)
        return if coerce.nil? || coerce.respond_to?(:call)

        raise ArgumentError, "Property :#{name} coerce: must respond to #call, got #{coerce.inspect}."
      end

      # Record even nil so a redeclared prop shadows an inherited coercion in
      # _coercion_for rather than walking up the superclass chain to it.
      def _register_coercion(name, coerce)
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

      # --- per-value conversion shared by from_params and from_serialized ---
      #
      # One external value becomes the declared prop type, or INVALID. The
      # entry point decides what INVALID means: from_params drops the key
      # (or the array element), from_serialized raises Dex::InvalidInput
      # with the value's path. Ordinary Ruby kwargs never come through here.

      INVALID = Object.new.freeze
      BOOLEAN_TOKENS = {
        "1" => true, "true" => true, "on" => true,
        "0" => false, "false" => false, "off" => false
      }.freeze

      # Lenient conversion for from_params: Rails index-keyed array params
      # are normalized, array entries are stripped and blank ones dropped,
      # and elements that cannot be converted are dropped one by one.
      def _coerce_param(name, type, raw)
        coercion = _coercion_for(name)
        inner = _without_nilable(type)
        return _convert_element(inner, raw, coercion) unless inner.is_a?(Literal::Types::ArrayType)

        values = raw.is_a?(Hash) ? raw.values : Array(raw)
        values
          .map { |v| v.is_a?(String) ? v.strip : v }
          .reject { |v| v.nil? || (v.is_a?(String) && v.empty?) }
          .map { |v| _convert_element(inner.type, v, coercion) }
          .reject { |v| INVALID.equal?(v) }
      end

      # Strict conversion for from_serialized: arrays must be Arrays, and
      # the first failure raises with its path ($.name or $.name[index]).
      def _coerce_serialized_param(name, type, raw)
        coercion = _coercion_for(name)
        inner = _without_nilable(type)

        if raw.nil?
          _raise_invalid_query_value(name, type) unless _allows_nil?(type)
          return nil
        end

        unless inner.is_a?(Literal::Types::ArrayType)
          value = _convert_element(inner, raw, coercion)
          _raise_invalid_query_value(name, type) if INVALID.equal?(value)
          return value
        end

        _raise_invalid_query_value(name, type) unless raw.is_a?(Array)

        raw.each_with_index.map do |element, index|
          value = _convert_element(inner.type, element, coercion)
          _raise_invalid_query_value(name, type, path: "$.#{name}[#{index}]") if INVALID.equal?(value)
          value
        end
      end

      # Converts one scalar: the coerce: hook or the built-in String parser
      # for String input, then the type check, which also enforces
      # constraints such as _Integer(1..). Non-null input that converts to
      # nil is a failure; nil itself is valid only for a nilable type.
      def _convert_element(type, raw, coercion)
        return _allows_nil?(type) ? nil : INVALID if raw.nil?

        value = if raw.is_a?(String)
          coercion ? coercion.call(raw) : _parse_string(type, raw)
        else
          raw
        end
        return INVALID if value.nil?

        (type === value) ? value : INVALID
      rescue ArgumentError, TypeError
        INVALID
      end

      def _parse_string(type, raw)
        type = _without_nilable(type)
        return raw if type === raw

        case type
        when Literal::Types::BooleanType
          BOOLEAN_TOKENS.fetch(raw.strip.downcase, INVALID)
        when Literal::Types::UnionType
          _parse_union_member(type, raw)
        when Symbol, Integer, Float
          # A primitive member of a _Union, e.g. :asc in _Union(:asc, :desc).
          (type.to_s == raw) ? type : INVALID
        else
          base = _coercion_class(type)
          base ? Dex::TypeCoercion.parse_scalar(base, raw) : INVALID
        end
      end

      def _parse_union_member(type, raw)
        (type.primitives.to_a + type.types).each do |member|
          value = begin
            _parse_string(member, raw)
          rescue ArgumentError, TypeError
            INVALID
          end
          return value if !INVALID.equal?(value) && member === value
        end
        INVALID
      end

      def _coercion_class(type)
        return type if type.is_a?(Class)
        return _coercion_class(type.type) if type.respond_to?(:type)

        if type.is_a?(Literal::Types::ConstraintType)
          type.object_constraints.each do |constraint|
            base = _coercion_class(constraint)
            return base if base
          end
        end

        nil
      end

      # Type membership of nil (nilable types, unions with nil), not a nil test.
      def _allows_nil?(type)
        type === nil # rubocop:disable Style/NilComparison
      end

      def _without_nilable(type)
        type.is_a?(Literal::Types::NilableType) ? type.type : type
      end

      def _raise_invalid_query_value(name, declared_type, path: "$.#{name}")
        expected = Dex::TypeSerializer.to_string(declared_type)
        raise Dex::InvalidInput.new(
          "#{Dex.label(self)} received an invalid value for :#{name}. Expected #{expected}.",
          path: path, expected: expected
        )
      end
    end
  end
end
