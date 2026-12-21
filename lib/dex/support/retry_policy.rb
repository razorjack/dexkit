# frozen_string_literal: true

module Dex
  # The `retries count, wait:` declaration shared by Event::Handler and
  # Webhook: argument validation and the delay before each retry. Mode
  # conflicts, storage, and re-enqueueing stay with each primitive.
  module RetryPolicy
    module_function

    # Validates a retries declaration and returns the config to store.
    def config(count, **options)
      unless count.is_a?(Integer) && count > 0
        raise ArgumentError, "retries count must be a positive Integer, got: #{count.inspect}"
      end

      if options.key?(:wait) && !(valid_delay?(options[:wait]) || options[:wait].is_a?(Proc))
        raise ArgumentError,
          "wait: must be a non-negative finite number of seconds or a Proc, got: #{options[:wait].inspect}"
      end

      { count: count, **options }
    end

    # Seconds to wait before retry number `attempt` (1-based): the declared
    # Numeric, the declared Proc's value, or exponential backoff.
    def delay(config, attempt)
      wait = config[:wait]
      case wait
      when Numeric then wait
      when Proc then checked_delay(wait.call(attempt), attempt)
      else 2**(attempt - 1)
      end
    end

    def checked_delay(value, attempt)
      return value if valid_delay?(value)

      raise ArgumentError,
        "retries wait: Proc returned #{value.inspect} for attempt #{attempt}. " \
        "Return a non-negative finite number of seconds."
    end

    def valid_delay?(value)
      value.is_a?(Numeric) && value.real? && value.finite? && value >= 0
    end
  end
end
