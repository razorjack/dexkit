# frozen_string_literal: true

module Dex
  class Event
    module ModeOverride
      HANDLER_MODE_KEY = :_dex_event_handler_mode_override
      VALID_MODES = %i[inline async].freeze

      class << self
        include ExecutionState

        def with(mode, &block)
          raise ArgumentError, "block required" unless block

          unless VALID_MODES.include?(mode)
            raise ArgumentError,
              "event handler mode override must be one of #{VALID_MODES.inspect}, got #{mode.inspect}"
          end

          if mode == :async && !defined?(ActiveJob::Base)
            raise LoadError,
              "Cannot override event handler mode to :async because ActiveJob is not loaded. " \
              "Add 'activejob' to your Gemfile, or use :inline."
          end

          previous = _execution_state[HANDLER_MODE_KEY]
          _execution_state[HANDLER_MODE_KEY] = mode
          yield
        ensure
          _execution_state[HANDLER_MODE_KEY] = previous
        end

        def current
          _execution_state[HANDLER_MODE_KEY]
        end

        def clear!
          _execution_state[HANDLER_MODE_KEY] = nil
        end
      end
    end
  end
end
