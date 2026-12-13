# frozen_string_literal: true

module Dex
  # Recursive helpers for Hash/Array data structures.
  module Deep
    module_function

    # Freezes value and every value nested in its Hashes and Arrays, in
    # place. Meant for JSON-shaped data, where every leaf is safe to freeze.
    def freeze!(value)
      case value
      when Hash then value.each_value { |nested| freeze!(nested) }
      when Array then value.each { |nested| freeze!(nested) }
      end
      value.freeze
    end

    # A frozen copy of the Hash, Array, and String structure. Other objects
    # (models, mocks, domain objects) are shared as-is and stay unfrozen:
    # they are usually unsafe to dup and are not this structure's to freeze.
    # A Hash subclass keeps its class, so a HashWithIndifferentAccess still
    # answers Symbol lookups.
    def frozen_copy(value)
      case value
      when Hash
        if value.instance_of?(Hash)
          value.to_h { |key, nested| [key, frozen_copy(nested)] }.freeze
        else
          value.dup.transform_values! { |nested| frozen_copy(nested) }.freeze
        end
      when Array then value.map { |nested| frozen_copy(nested) }.freeze
      when String then value.frozen? ? value : value.dup.freeze
      else value
      end
    end

    def symbolize_keys(value)
      case value
      when Hash then value.to_h { |key, nested| [key.to_sym, symbolize_keys(nested)] }
      when Array then value.map { |nested| symbolize_keys(nested) }
      else value
      end
    end
  end
end
