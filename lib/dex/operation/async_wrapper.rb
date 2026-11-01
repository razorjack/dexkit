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
        def async(**options)
          validate_options!(options, %i[queue in at], :async)
          set(:async, **options)
          AsyncWrapper.validate_merged_schedule!(settings_for(:async), self)
        end
      end

      extend Dex::Concern

      def async(**options)
        self.class.validate_options!(options, %i[queue in at], :async)
        AsyncWrapper.validate_schedule!(options)
        Operation::AsyncProxy.new(self, **options)
      end
    end
  end
end
