# frozen_string_literal: true

module Dex
  class Layer
    # Layer DSL modules store declarations in ivars on the user's class
    # (@_guards, @_error_definitions, ...). Subclasses must see parent
    # declarations, so reads walk the superclass chain. own_list is the
    # write side; the two walkers are the read side, shared by all layer
    # state readers.

    # Returns klass's own ivar array, creating it on first write. Never
    # returns an inherited array, so appending cannot leak into a parent.
    def self.own_list(klass, ivar)
      klass.instance_variable_get(ivar) || klass.instance_variable_set(ivar, [])
    end

    # Concatenates per-class ivar arrays along the ancestry, parent entries
    # first. An optional block extracts the list from each class's stored
    # state (e.g., picking one bucket out of a Hash).
    def self.inherited_list(klass, ivar)
      list = []
      while klass
        state = klass.instance_variable_get(ivar)
        if state
          values = block_given? ? yield(state) : state
          list = values + list
        end
        klass = klass.superclass
      end
      list
    end

    # Returns the nearest ivar value walking from klass up its ancestry.
    def self.inherited_value(klass, ivar)
      while klass
        value = klass.instance_variable_get(ivar)
        return value unless value.nil?

        klass = klass.superclass
      end
      nil
    end

    private_class_method :own_list, :inherited_list, :inherited_value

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
        HaltInterceptor.new { next_step.call }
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
