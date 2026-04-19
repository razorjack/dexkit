# frozen_string_literal: true

module Dex
  class Operation
    module ResultCoder
      VALUE_KEY = "_dex_value"

      module_function

      def encode(result, operation_class)
        success_type = operation_class.respond_to?(:success) && Layer::Result.success_type(operation_class)

        if success_type
          result.nil? ? nil : operation_class.send(:_serialize_value, success_type, result)
        else
          case result
          when nil then nil
          when Hash then Dex::Wire::Sanitizer.call(result)
          else { VALUE_KEY => Dex::Wire::Sanitizer.call(result) }
          end
        end
      end

      def decode(stored, operation_class = nil)
        return nil if stored.nil?

        if operation_class
          success_type = operation_class.respond_to?(:success) && Layer::Result.success_type(operation_class)
          if success_type
            return operation_class.send(:_coerce_value, success_type, stored)
          end
        end

        unwrap(stored)
      end

      def unwrap(stored)
        return stored unless stored.is_a?(Hash) && stored.key?(VALUE_KEY)

        stored[VALUE_KEY]
      end
    end
  end
end
