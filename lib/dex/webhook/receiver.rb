# frozen_string_literal: true

require "digest"

module Dex
  class Webhook
    # The fixed receiver: read → verify → parse → route → extract →
    # claim/snapshot → enqueue-or-execute, then fixed finalization
    # (claim transition → respond → instrument). Deliberately not a
    # pipeline — nothing to remove, reorder, shadow, or wrap; the trust
    # boundary is executor-owned, like the authorization gate.
    class Receiver
      Outcome = Struct.new(:status, :code, :exception, keyword_init: true)

      # A verify block returning anything but true/false is a verifier
      # bug, not a rejection — classified :failed so a broken verifier
      # can never quietly tell the provider "unauthorized".
      class VerifierContract < StandardError; end

      def self.receive(owner, input, skip_verification: false)
        new(owner, input, skip_verification: skip_verification).receive
      end

      # Shared outcome classification for the inline receiver and the
      # worker-side redrive: exception → failed; recorded denial →
      # unauthorized; disposition halt → discarded/failed/reply; a normal
      # return → handled. Returns [outcome, reply].
      def self.classify(instance, exception)
        return [Outcome.new(status: :failed, exception: exception), nil] if exception
        return [Outcome.new(status: :unauthorized), nil] if instance._webhook_unauthorized

        halt = instance._webhook_disposition
        case halt&.kind
        when :discard then [Outcome.new(status: :discarded, code: halt.code), nil]
        when :fail then [Outcome.new(status: :failed, code: halt.code), nil]
        when :reply then [Outcome.new(status: :handled), halt.reply]
        else [Outcome.new(status: :handled), nil]
        end
      end

      def initialize(owner, input, skip_verification: false)
        @owner = owner
        @input = input
        @skip_verification = skip_verification
        @execution_id = Dex::Id.generate("wh_")
        @received_at = Time.now.utc
        @target = nil
        @route_value = nil
        @delivery_id = nil
        @claim = nil
        @reply = nil
        @trace_id = nil
        @actor_descriptor = nil
        @dedup_key = nil
        @retry_after = nil
        @request = nil
        @payload = nil
        @props = nil
        @actor_principal = nil
        @custom_actor = nil
      end

      def receive
        @started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        @owner._webhook_validate_endpoint!
        notify_received
        outcome = begin
          catch(:_dex_webhook_outcome) { process }
        rescue StandardError, NotImplementedError => e
          # A store outage or receiver bug is a failure like any other:
          # captured, instrumented, answered 500 — never raised at the
          # provider. NotImplementedError (a ScriptError, e.g. an
          # unimplemented #perform) is captured here too, not escaped.
          Outcome.new(status: :failed, exception: e)
        end
        finalize(outcome)
      end

      private

      def finish(status, code: nil, exception: nil)
        throw(:_dex_webhook_outcome, Outcome.new(status: status, code: code, exception: exception))
      end

      def source = @owner._webhook_source

      # === Fixed phases ===================================================

      def process
        build_request
        run_verification
        parse_payload
        resolve_target
        extract_props
        resolve_dedup_key
        resolve_actor
        claim_delivery

        if @target._webhook_mode == :async
          enqueue_delivery
        else
          execute_inline
        end
      end

      def build_request
        @request = Request.from(@input, owner: @owner)
      rescue Request::Oversized
        finish(:oversized)
      end

      def run_verification
        return if @skip_verification

        stance = @owner._webhook_verify
        return if stance[:kind] == :disabled

        result = begin
          case stance[:kind]
          when :block then @request.instance_exec(&stance[:block])
          when :callable then stance[:callable].call(@request)
          end
        rescue Dex::InvalidInput
          # The verify block touched payload and parsing failed: classified
          # by what broke (:malformed), not by where it was observed.
          finish(:malformed)
        rescue StandardError, NotImplementedError => e
          # Couldn't check is not checked-and-wrong: the safe default is a
          # retryable failure, never a 401.
          finish(:failed, exception: e)
        end

        case result
        when true then nil
        when false then finish(:rejected)
        else
          finish(:failed, exception: VerifierContract.new(
            "#{@owner.name || @owner} verify returned #{result.inspect} (#{result.class}). " \
            "The verify contract is strictly boolean: return true to proceed, false to " \
            "reject — rescue known signature exceptions into false yourself."
          ))
        end
      end

      def parse_payload
        @payload = @request.payload
      rescue Dex::InvalidInput
        finish(:malformed)
      rescue StandardError, NotImplementedError => e
        finish(:failed, exception: e)
      end

      def resolve_target
        route = @owner._webhook_route_block
        unless route
          @target = @owner
          return
        end

        value = evaluate_envelope_block(route)
        usable = (value.is_a?(String) || value.is_a?(Symbol)) && !value.to_s.strip.empty?
        # A route block returning nil, blank, or a non-String means the
        # envelope contract is broken — :malformed, never "unmatched".
        finish(:malformed) unless usable

        @route_value = value.to_s
        @target = Routing.table_for(@owner)[@route_value]
        finish(:unmatched) unless @target
      end

      def extract_props
        @props = Extraction.extract(@target, @payload)
      rescue Dex::InvalidInput
        finish(:malformed)
      end

      def resolve_dedup_key
        stance = @owner._webhook_dedup
        return if stance[:kind] == :disabled

        value = evaluate_envelope_block(stance[:block])
        if value.nil? || value.to_s.strip.empty?
          # Never a shared "" key collapsing all deliveries into one.
          finish(:malformed)
        end

        @delivery_id = value.to_s
        @dedup_key = Digest::SHA256.hexdigest("#{source}/#{@delivery_id}")
      end

      def resolve_actor
        block = @target._webhook_actor
        @actor_principal =
          if block
            @request.instance_exec(&block)
          else
            { type: "webhook", id: source.to_s }
          end
        # Canonicalize early so an unrestorable actor fails the delivery
        # before the claim is written.
        @actor_descriptor = Dex::Identity.canonicalize(@actor_principal, {})
        @custom_actor = !block.nil?
      rescue Dex::InvalidInput
        finish(:malformed)
      rescue StandardError, NotImplementedError => e
        finish(:failed, exception: e)
      end

      def evaluate_envelope_block(block)
        @request.instance_exec(&block)
      rescue Dex::InvalidInput
        finish(:malformed)
      rescue StandardError, NotImplementedError => e
        finish(:failed, exception: e)
      end

      # === Claim & execution ==============================================

      def claim_delivery
        return unless @dedup_key || @target._webhook_mode == :async

        result = Delivery.claim(
          key: @dedup_key || Digest::SHA256.hexdigest("#{source}/#{@execution_id}"),
          attrs: claim_attrs
        )
        case result[:status]
        when :claimed then @claim = result
        when :duplicate then finish(:duplicate)
        when :concurrent
          @retry_after = result[:retry_after]
          finish(:concurrent)
        end
      rescue Dex::Wire::UnsafeValue => e
        finish(:failed, exception: ArgumentError.new(
          "#{@target.name || @target} delivery cannot be snapshotted: #{e.message}. " \
          "Parser output must be JSON-primitive data — derive rich types with prop/coerce:."
        ))
      end

      def claim_attrs
        {
          external_id: @delivery_id,
          source: source.to_s,
          webhook_class: @target.name,
          route_value: @route_value,
          received_at: @received_at,
          snapshot: Snapshot.encode(
            payload: @payload,
            route_value: @route_value,
            headers: allowlisted_headers,
            actor_descriptor: @actor_descriptor,
            custom_actor: @custom_actor,
            received_at: @received_at
          )
        }
      end

      def execute_inline
        if @claim
          Delivery.with_heartbeat(@claim) { run_inline }
        else
          run_inline
        end
      end

      def run_inline
        instance = build_instance
        exception = nil
        begin
          Dex.with_actor(@actor_principal) do
            frame = Trace::Frame::External.new(
              id: @execution_id, kind: "webhook", target: @target.name, duration_ms: nil
            )
            Dex::Trace.with_frame(frame) do
              @trace_id = Dex::Trace.trace_id
              instance.send(:call!)
            end
          end
        rescue StandardError, NotImplementedError => e
          exception = e
        end

        outcome_from(instance, exception)
      end

      def outcome_from(instance, exception)
        outcome, reply = Receiver.classify(instance, exception)
        @reply = reply if reply
        outcome
      end

      def build_instance
        instance = @target.new(**@props)
        instance.instance_variable_set(:@payload, @payload)
        instance.instance_variable_set(:@metadata, metadata)
        instance.instance_variable_set(:@_dex_execution_id, @execution_id)
        instance
      end

      def metadata
        Metadata.new(
          delivery_id: @delivery_id,
          execution_id: @execution_id,
          received_at: @received_at,
          headers: allowlisted_headers
        )
      end

      def allowlisted_headers
        @target._webhook_persist_headers.each_with_object({}) do |name, result|
          value = @request.headers[name]
          result[name] = value if value
        end.freeze
      end

      def enqueue_delivery
        Delivery.enqueue(@target, @claim)
        finish(:accepted)
      rescue => e
        # Snapshot committed but the enqueue failed — the classic outbox
        # crash window. Leave the claim processing: recover re-enqueues it
        # once the lease expires, and the provider still holds the
        # delivery. Answer 500 either way.
        @claim = nil
        finish(:failed, exception: e)
      end

      # === Fixed finalization =============================================

      def finalize(outcome)
        outcome = finalize_claim(outcome)
        prelim = begin
          preliminary_receipt(outcome)
        rescue => e
          # An unserializable reply! body must not make receive raise:
          # the delivery outcome (and its claim) stands; the wire answer
          # becomes a 500 with the exception captured.
          @reply = nil
          outcome = Outcome.new(status: :failed, code: outcome.code, exception: e)
          preliminary_receipt(outcome)
        end
        receipt = apply_respond(prelim)
        notify_finished(receipt, outcome)
        receipt
      end

      def finalize_claim(outcome)
        return outcome unless @claim

        Delivery.finalize(@claim, outcome)
        outcome
      rescue => e
        # The work may have run but its claim outcome couldn't be
        # recorded. Answer 500 so the provider redelivers — dedup will
        # reclaim the row once the lease expires.
        Outcome.new(status: :failed, code: outcome.code, exception: e)
      end

      def preliminary_receipt(outcome)
        headers = {}
        body = ""
        http_status = Receipt::DEFAULT_HTTP_STATUS.fetch(outcome.status)
        http_status = 422 if outcome.status == :unmatched && @owner._webhook_unmatched == :error
        headers["Retry-After"] = @retry_after.to_s if outcome.status == :concurrent && @retry_after

        if @reply
          if @reply.key?(:json)
            body = JSON.generate(@reply[:json])
            headers["Content-Type"] = "application/json"
          else
            body = @reply[:body]
            headers["Content-Type"] = @reply[:content_type] if @reply[:content_type]
          end
        end

        Receipt.new(
          status: outcome.status,
          code: outcome.code,
          http_status: http_status,
          webhook_class: @target || @owner,
          execution_id: @execution_id,
          delivery_id: @delivery_id,
          response_headers: headers.freeze,
          response_body: body.freeze,
          exception: outcome.exception
        )
      end

      def apply_respond(prelim)
        # Nearest-wins from the matched class when there is one, so a
        # routed leaf's respond override is honored; early outcomes
        # (oversized, rejected, unmatched) only have the owner.
        responder = (@target || @owner)._webhook_respond
        return prelim unless responder

        response = Response.new(
          status: prelim.http_status,
          headers: prelim.response_headers,
          body: prelim.response_body
        )
        begin
          responder.call(prelim, response)
          prelim.with(
            http_status: response.status,
            response_headers: response.headers.freeze,
            response_body: response.body.freeze
          )
        rescue => e
          # A broken respond block must be loud: the delivery outcome
          # stands (claims are already terminal), but the wire answer
          # becomes a 500 and the exception is captured.
          prelim.with(
            status: :failed, http_status: 500,
            response_headers: {}.freeze, response_body: "", exception: e
          )
        end
      end

      # === Instrumentation ================================================

      def notify_received
        Dex::Instrumentation.notify(:webhook_received,
          source: source,
          class: @owner,
          execution_id: @execution_id,
          trace_id: Dex::Trace.trace_id)
      end

      def notify_finished(receipt, outcome)
        duration_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - @started_at) * 1000).round(3)
        payload = {
          status: receipt.status,
          code: receipt.code,
          duration_ms: duration_ms,
          source: source,
          route: @route_value,
          class: @target || @owner,
          execution_id: @execution_id,
          delivery_id: @delivery_id,
          trace_id: @trace_id || Dex::Trace.trace_id,
          actor: reduced_actor
        }
        Dex::Instrumentation.notify(:webhook_finished, **payload)

        exception = receipt.exception
        Dex::Instrumentation.notify(:webhook_failed, exception: exception, **payload) if exception
        nil
      end

      def reduced_actor
        return nil unless @actor_descriptor

        { type: @actor_descriptor[:type], id: @actor_descriptor[:id] }.compact
      end
    end
  end
end
