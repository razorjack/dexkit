# frozen_string_literal: true

require_relative "wire/failed_outcome"
require_relative "wire/sanitizer"
require_relative "wire/strict"

module Dex
  # Canonical wire-format codec for Ok/Err/failed outcomes.
  #
  # Wire's one job is to turn a block's outcome (including uncaught
  # exceptions) into a JSON-safe Hash, and back. It's the lingua franca
  # for anything that has to ship an outcome across a process boundary:
  # cross-service RPC, audit logs, replay-from-storage, async job results.
  module Wire
    class << self
      # Run a block and return a wire-safe outcome hash.
      #
      # - Dex::Ok   -> { status: "ok", value: ... }
      # - Dex::Err  -> { status: "error", code:, message:, details: }
      # - raises    -> { status: "failed", service:, operation:,
      #                  exception_class:, exception_message:, trace_id: }
      #
      # service: and operation: are identity labels baked into the failed
      # outcome so the other side has enough to route the exception back.
      # When service: is nil, Dex.configuration.service_name is used as a
      # default so failed outcomes get identified without every caller
      # having to wire it manually.
      def execute(operation: nil, service: nil)
        service ||= Dex.configuration.service_name

        # A Dex::Error that propagates out of the block is a business error,
        # not a crash. Re-encode it as {status: "error"} so callers using
        # `.call!` (which raises Dex::Error) get the same wire shape as
        # callers using `.call` (which returns Dex::Err).
        #
        # Only the block's own execution belongs in the generic "failed"
        # rescue. A bug in encode (the block returned a raw value instead
        # of Ok/Err) must propagate as a local API misuse.
        result = begin
          yield
        rescue Dex::Error => e
          return encode(Dex::Err.new(e))
        rescue Dex::NotAuthorized => e
          # Denial is caught before the generic failure capture: it is a
          # decision, not a crash, and it crosses the wire as its own
          # canonical status carrying only the reduced descriptor fields.
          return {
            status: "denied",
            operation: e.operation,
            action: e.action&.to_s,
            actor: e.actor_descriptor,
            target: e.target_descriptor,
            trace_id: Dex::Trace.trace_id
          }.compact
        rescue => e
          return {
            status: "failed",
            service: service,
            operation: operation,
            exception_class: e.class.name,
            exception_message: e.message,
            trace_id: Dex::Trace.trace_id
          }.compact
        end

        encode(result)
      end

      # Encode a known Ok/Err without running a block.
      def encode(result)
        case result
        when Dex::Ok
          { status: "ok", value: Sanitizer.call(result.value) }
        when Dex::Err
          err = result.error
          hash = { status: "error", code: err.code.to_s, message: err.message }
          # Sanitize details symmetrically with Ok values. Wire is a JSON-safe
          # surface, so symbol keys and non-primitive values get normalized the
          # same way on both sides of the outcome split.
          hash[:details] = Sanitizer.call(err.details) if err.details
          hash
        else
          raise ArgumentError,
            "Dex::Wire.encode expects Dex::Ok or Dex::Err, got #{result.class}"
        end
      end

      # Sentinel for "this key is unknown." Used by routing layers that
      # don't want to treat an unknown key as a crash.
      def not_found(key:)
        { status: "not_found", key: key }
      end

      # Decode a wire hash back to Ok/Err (or raise for failed/not_found/malformed).
      #
      # Recognized-but-truncated payloads (e.g. {"status":"error"} with no code
      # or message) raise MalformedResponse rather than silently becoming an Err
      # with nils. Transport corruption must stay distinguishable from a real
      # business error.
      def decode(hash)
        case HashAccess.fetch(hash, :status)
        when "ok"
          Dex::Ok.new(HashAccess.fetch(hash, :value))
        when "error"
          code = HashAccess.fetch(hash, :code)
          message = HashAccess.fetch(hash, :message)
          require_fields!(hash, "error", code: code, message: message)
          Dex::Err.new(Dex::Error.new(code.to_sym, message,
            details: HashAccess.fetch(hash, :details)))
        when "failed"
          exception_class = HashAccess.fetch(hash, :exception_class)
          exception_message = HashAccess.fetch(hash, :exception_message)
          require_fields!(hash, "failed",
            exception_class: exception_class, exception_message: exception_message)
          raise FailedOutcome.from_hash(hash)
        when "denied"
          operation = HashAccess.fetch(hash, :operation)
          require_fields!(hash, "denied", operation: operation)
          raise Dex::NotAuthorized.new(
            operation: operation,
            action: HashAccess.fetch(hash, :action)&.to_sym,
            actor_descriptor: symbolize_descriptor(HashAccess.fetch(hash, :actor)),
            target_descriptor: symbolize_descriptor(HashAccess.fetch(hash, :target))
          )
        when "not_found"
          key = HashAccess.fetch(hash, :key)
          require_fields!(hash, "not_found", key: key)
          raise NotFound.new(key: key)
        else
          raise MalformedResponse, "Unrecognized wire response: #{hash.inspect}"
        end
      end

      private

      def symbolize_descriptor(value)
        return nil unless value.is_a?(Hash)

        value.each_with_object({}) { |(k, v), h| h[k.to_sym] = v }
      end

      # Only nil values count as "missing" here. An encoded Err with an
      # intentionally empty message is allowed to round-trip; decode is
      # guarding against transport truncation, not shape opinions.
      def require_fields!(hash, status, **fields)
        missing = fields.select { |_, v| v.nil? }.keys
        return if missing.empty?

        raise MalformedResponse,
          "#{status} wire response missing required field(s) " \
          "#{missing.map(&:to_s).map(&:inspect).join(", ")}: #{hash.inspect}"
      end
    end
  end
end
