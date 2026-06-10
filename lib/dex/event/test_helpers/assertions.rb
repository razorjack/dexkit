# frozen_string_literal: true

module Dex
  class Event
    module TestHelpers
      def assert_event_published(event_class, msg: nil, **expected_props)
        matching = _dex_find_published_events(event_class, expected_props)
        assert matching.any?,
          msg || _dex_event_published_failure_message(event_class, expected_props)
      end

      def refute_event_published(event_class = nil, msg: nil, **expected_props)
        if event_class.nil? && !expected_props.empty?
          raise ArgumentError,
            "refute_event_published received prop filters #{expected_props.inspect} without an event class. " \
            "Pass the event class as the first argument."
        end

        if event_class.nil?
          assert _dex_published_events.empty?,
            msg || "Expected no events published, but #{_dex_published_events.size} were:\n#{_dex_event_list}"
        else
          matching = _dex_find_published_events(event_class, expected_props)
          assert matching.empty?,
            msg || "Expected no #{event_class.name || event_class} events published, but found #{matching.size}"
        end
      end

      def assert_event_count(event_class, count, msg: nil)
        matching = _dex_find_published_events(event_class, {})
        assert_equal count, matching.size,
          msg || "Expected #{count} #{event_class.name || event_class} events, got #{matching.size}"
      end

      def assert_publishes(event_class, msg: nil, **expected_props, &block)
        events_before = _dex_published_events.size
        capture_events(&block)
        new_events = _dex_published_events[events_before..]
        matching = new_events.select do |event|
          next false unless event.is_a?(event_class)

          expected_props.all? { |key, value| event.respond_to?(key) && event.public_send(key) == value }
        end
        assert matching.any?,
          msg || _dex_publishes_failure_message(event_class, expected_props, new_events)
      end

      private

      def _dex_publishes_failure_message(event_class, expected_props, new_events)
        name = event_class.name || event_class.to_s
        if new_events.empty?
          "Expected #{name} to be published, but no events were published in the block"
        else
          msg = "Expected #{name} to be published"
          msg += " with #{expected_props.inspect}" unless expected_props.empty?
          list = new_events.map.with_index { |e, i| "  #{i + 1}. #{e.class.name || e.class}" }.join("\n")
          msg + ", but only found:\n#{list}"
        end
      end

      def _dex_find_published_events(event_class, expected_props)
        _dex_published_events.select do |event|
          next false unless event.is_a?(event_class)

          expected_props.all? do |key, value|
            event.respond_to?(key) && event.public_send(key) == value
          end
        end
      end

      def _dex_event_published_failure_message(event_class, expected_props)
        name = event_class.name || event_class.to_s
        if _dex_published_events.empty?
          "Expected #{name} to be published, but no events were published"
        else
          msg = "Expected #{name} to be published"
          msg += " with #{expected_props.inspect}" unless expected_props.empty?
          msg + ", but only found:\n#{_dex_event_list}"
        end
      end

      def _dex_event_list
        _dex_published_events.map.with_index do |event, i|
          "  #{i + 1}. #{event.class.name || event.class}"
        end.join("\n")
      end
    end
  end
end
