# frozen_string_literal: true

module Dex
  module Wire
    # Raised by Wire.decode when the wire payload describes an uncaught
    # exception captured by Wire.execute. Carries enough context to find
    # the crashing service, operation, and trace.
    class FailedOutcome < StandardError
      attr_reader :service, :operation, :exception_class, :exception_message, :trace_id

      def initialize(service:, operation:, exception_class:, exception_message:, trace_id:)
        @service = service
        @operation = operation
        @exception_class = exception_class
        @exception_message = exception_message
        @trace_id = trace_id
        super(format_message)
      end

      def self.from_hash(hash)
        new(
          service: Dex::HashAccess.fetch(hash, :service),
          operation: Dex::HashAccess.fetch(hash, :operation),
          exception_class: Dex::HashAccess.fetch(hash, :exception_class),
          exception_message: Dex::HashAccess.fetch(hash, :exception_message),
          trace_id: Dex::HashAccess.fetch(hash, :trace_id)
        )
      end

      private

      def format_message
        location = [service, operation].compact.reject { |s| s.to_s.empty? }.join("/")
        location = "(unknown)" if location.empty?
        "Outcome failed in #{location}: #{exception_class}: #{exception_message} [trace: #{trace_id || "-"}]"
      end
    end

    # Raised by Wire.decode on a not_found wire hash. Routing layers can
    # produce this via Wire.not_found(key:) when a lookup key is unknown.
    class NotFound < StandardError
      attr_reader :key

      def initialize(key:)
        @key = key
        super("Wire response: not_found for key #{key.inspect}")
      end
    end

    # Raised by Wire.decode when the hash shape isn't recognized.
    class MalformedResponse < StandardError; end
  end
end
