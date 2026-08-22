# frozen_string_literal: true

module Dex
  class Webhook
    # The constrained mutation surface handed to respond blocks: status,
    # header, and body setters — never the raw response object, so the
    # rendering stays header-safe by construction.
    class Response
      def initialize(status:, headers: {}, body: "")
        @status = status
        @headers = headers.dup
        @body = body
      end

      # With no argument, reads the status; with one, sets it.
      def status(code = nil)
        return @status if code.nil?

        unless code.is_a?(Integer) && (100..599).cover?(code)
          raise ArgumentError, "response status must be an Integer HTTP status, got #{code.inspect}."
        end

        @status = code
      end

      def header(name, value)
        unless name.is_a?(String) && !name.strip.empty?
          raise ArgumentError, "response header name must be a non-blank String, got #{name.inspect}."
        end
        raise ArgumentError, "response header value must be a String, got #{value.inspect}." unless value.is_a?(String)

        @headers[name] = value
      end

      # With no argument, reads the body; with one, sets it.
      def body(value = nil)
        return @body if value.nil?

        raise ArgumentError, "response body must be a String, got #{value.inspect}." unless value.is_a?(String)

        @body = value
      end

      def json(value)
        @body = JSON.generate(value)
        @headers["Content-Type"] = "application/json"
        @body
      end

      def headers
        @headers.dup
      end
    end
  end
end
