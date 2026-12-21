# frozen_string_literal: true

module Dex
  class Operation
    # The async DSL: class-level `async` declares defaults, instance-level
    # `async` returns an AsyncProxy. A proxy factory, not a pipeline layer.
    module AsyncWrapper
      # Nil values count as absent, so `async(in: nil, at: t)` is fine.
      def self.validate_schedule!(options)
        return if options[:in].nil? || options[:at].nil?

        raise ArgumentError, "async accepts in: or at:, not both."
      end

      # Validates each given value; nil clears an inherited default. queue
      # is a non-blank Symbol or String, in: a non-negative finite number
      # of seconds or an ActiveSupport::Duration, at: a Time-like value.
      def self.validate_values!(options, subject)
        queue = options[:queue]
        named = (queue.is_a?(Symbol) || queue.is_a?(String)) && !queue.to_s.strip.empty?
        unless queue.nil? || named
          raise ArgumentError,
            "#{Dex.label(subject)} async queue: must be a non-blank Symbol or String, got #{queue.inspect}."
        end

        delay = options[:in]
        unless delay.nil? || valid_delay?(delay)
          raise ArgumentError,
            "#{Dex.label(subject)} async in: must be a non-negative number of seconds or an " \
            "ActiveSupport::Duration (e.g. 5.minutes), got #{delay.inspect}."
        end

        at = options[:at]
        return if at.nil? || time_like?(at)

        raise ArgumentError,
          "#{Dex.label(subject)} async at: must be a Time, DateTime, or ActiveSupport::TimeWithZone " \
          "(e.g. 1.hour.from_now), got #{at.inspect}."
      end

      def self.valid_delay?(delay)
        if defined?(ActiveSupport::Duration) && delay.is_a?(ActiveSupport::Duration)
          delay.to_f >= 0
        else
          delay.is_a?(Numeric) && delay.real? && delay.finite? && delay >= 0
        end
      end

      def self.time_like?(value)
        value.is_a?(Time) || (defined?(DateTime) && value.is_a?(DateTime)) ||
          (defined?(ActiveSupport::TimeWithZone) && value.is_a?(ActiveSupport::TimeWithZone))
      end

      private_class_method :valid_delay?, :time_like?

      # Validates the merged async settings for a class. `set` merges options
      # across every `async` declaration and inheritance, so `async in: 300`
      # then `async at: t` (or a parent in: plus a child at:) only conflict
      # once merged. Nil values count as absent.
      def self.validate_merged_schedule!(settings, subject)
        return if settings[:in].nil? || settings[:at].nil?

        raise ArgumentError,
          "#{Dex.label(subject)} declares async with both in: and at:. Async " \
          "settings merge across async declarations and inherited defaults, so an " \
          "in: from one and an at: from another still conflict. Use only one; pass " \
          "in: nil (or at: nil) to clear an inherited value."
      end

      module ClassMethods
        # Validates the declaration merged with the current settings before
        # storing it, so a rejected declaration leaves the settings intact.
        def async(**options)
          validate_options!(options, %i[queue in at], :async)
          AsyncWrapper.validate_values!(options, self)
          AsyncWrapper.validate_merged_schedule!(settings_for(:async).merge(options), self)
          set(:async, **options)
        end

        # Re-enqueues a failed async run up to count times. Business
        # errors and denials are never retried.
        def retries(count, **options)
          validate_options!(options, %i[wait], :retries)
          set(:async, retries: Dex::RetryPolicy.config(count, **options))
        end
      end

      extend Dex::Concern

      def async(**options)
        self.class.validate_options!(options, %i[queue in at], :async)
        AsyncWrapper.validate_values!(options, self.class)
        AsyncWrapper.validate_schedule!(options)
        Operation::AsyncProxy.new(self, **options)
      end
    end
  end
end
