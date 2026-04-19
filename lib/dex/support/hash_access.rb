# frozen_string_literal: true

module Dex
  # Tiny utility for reading a value out of a hash by either symbol or
  # string key. Used wherever dexkit straddles a serialization boundary
  # (Wire payloads, reconstructed event metadata, failed-outcome hashes)
  # so each consumer doesn't reinvent the two-key lookup.
  module HashAccess
    module_function

    # Return hash[key] if present, else hash[key.to_s] if present, else nil.
    # Returns nil when the input isn't a Hash, so callers don't need to
    # guard against malformed input at every site.
    def fetch(hash, key)
      return nil unless hash.is_a?(Hash)

      hash.key?(key) ? hash[key] : hash[key.to_s]
    end
  end
end
