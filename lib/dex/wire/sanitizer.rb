# frozen_string_literal: true

module Dex
  module Wire
    # JSON-safe normalizer used by Wire and anywhere else a value needs to
    # cross a serialization boundary without leaking symbol keys or opaque
    # objects. Recursive: Symbols become Strings, Hash keys are stringified,
    # Arrays are mapped, Exceptions become "Class: message", and any object
    # with a non-identity as_json is serialized and re-sanitized.
    module Sanitizer
      module_function

      def call(value) # rubocop:disable Metrics/MethodLength
        case value
        when NilClass, String, Integer, Float, TrueClass, FalseClass then value
        when Symbol then value.to_s
        when Hash
          value.each_with_object({}) do |(key, nested), result|
            result[key.to_s] = call(nested)
          end
        when Array then value.map { |v| call(v) }
        when Exception then "#{value.class}: #{value.message}"
        else
          if value.respond_to?(:as_json)
            serialized = value.as_json
            return call(serialized) unless serialized.equal?(value)
          end

          value.to_s
        end
      end
    end
  end
end
