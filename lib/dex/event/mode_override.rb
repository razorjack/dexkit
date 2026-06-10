# frozen_string_literal: true

module Dex
  class Event
    module ModeOverride
      HANDLER_MODE_KEY = :_dex_event_handler_mode_override

      class << self
        include ExecutionState

        def with(mode, &block)
          raise ArgumentError, "block required" unless block

          Dex::Event::Handler.validate_mode!(mode, subject: "event handler mode override")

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
