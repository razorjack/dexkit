# frozen_string_literal: true

module Dex
  # The one typed failure for all strict input problems: unknown keys,
  # duplicate keys, wrong key types, unsafe or uncoercible values, and
  # pagination violations. Raised by Dex::Input and the strict boundaries
  # built on it (call_serialized, Query.from_serialized, Kiosk dispatch).
  #
  # Value-blind by contract: the error carries the path and the expected
  # type, never the offending value — messages are safe to relay to
  # external callers.
  #
  # Subclasses ArgumentError: at an in-process call site, invalid input is
  # argument misuse.
  class InvalidInput < ArgumentError
    attr_reader :path, :expected

    def initialize(message, path: nil, expected: nil)
      @path = path
      @expected = expected
      super(message)
    end
  end
end
