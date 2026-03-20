# frozen_string_literal: true

module Dex
  class Layer
    def call(ctx, &next_step)
      next_step.call
    end

    def explain(ctx)
      nil
    end

    # Runs next_step, captures the outcome, yields it to the block,
    # then re-propagates errors/exceptions so the outer pipeline sees them.
    #
    # The observer block is guarded — if it raises, the original outcome
    # is still re-propagated and the observer error is logged via Dex.warn.
    #
    # Usage in a layer:
    #   def call(ctx, &next_step)
    #     capture_outcome(next_step) do |outcome|
    #       persist(ctx, outcome)
    #     end
    #   end
    def capture_outcome(next_step, &observer)
      exception = nil
      interceptor = begin
        Operation::HaltInterceptor.new { next_step.call }
      rescue => e
        exception = e
        nil
      end

      outcome = if exception
        { status: :failed, exception: exception }
      elsif interceptor.error?
        h = interceptor.halt
        { status: :error, code: h.error_code, message: h.error_message, details: h.error_details }
      else
        { status: :completed, result: interceptor.result }
      end

      begin
        observer.call(outcome)
      rescue => observer_error
        Dex.warn("capture_outcome observer failed: #{observer_error.message}")
      end

      raise exception if exception
      interceptor.rethrow!
      interceptor.result
    end

    # Reads a stored outcome from a record-like object and re-injects it
    # into the pipeline: returns the decoded result, or raises Dex::Error.
    # Only terminal outcomes (completed, error) can be replayed.
    # Non-terminal states (pending, running, failed) raise ArgumentError.
    def replay_outcome(record, operation_class)
      case record.status.to_s
      when "completed"
        stored = record.respond_to?(:result) ? record.result : nil
        value = Operation::ResultCoder.decode(stored, operation_class)
        symbolize_keys(value)
      when "error"
        code = record.error_code
        details = record.respond_to?(:error_details) ? record.error_details : nil
        raise Dex::Error.new(
          code&.to_sym || :unknown,
          record.error_message || code.to_s,
          details: symbolize_keys(details)
        )
      else
        raise ArgumentError,
          "replay_outcome expects a terminal record (completed or error), " \
          "got status: #{record.status.inspect}. " \
          "Handle pending, running, and failed states explicitly in your layer."
      end
    end

    private

    def symbolize_keys(value)
      case value
      when Hash
        value.each_with_object({}) { |(k, v), h| h[k.to_sym] = symbolize_keys(v) }
      when Array
        value.map { |v| symbolize_keys(v) }
      else
        value
      end
    end
  end
end
