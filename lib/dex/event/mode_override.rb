# frozen_string_literal: true

module Dex
  class Event
    module ModeOverride
      HANDLER_MODE_KEY = :_dex_event_handler_mode_override

      class << self
        def with(mode, &block)
          raise ArgumentError, "block required" unless block

          Dex::Event::Handler.validate_mode!(mode, subject: "event handler mode override")

          previous = Fiber[HANDLER_MODE_KEY]
          Fiber[HANDLER_MODE_KEY] = mode
          yield
        ensure
          Fiber[HANDLER_MODE_KEY] = previous
        end

        def current
          Fiber[HANDLER_MODE_KEY]
        end

        def clear!
          Fiber[HANDLER_MODE_KEY] = nil
        end
      end
    end
  end
end
