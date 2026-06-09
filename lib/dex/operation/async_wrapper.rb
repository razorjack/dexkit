# frozen_string_literal: true

module Dex
  module AsyncWrapper
    def self.validate_schedule!(options)
      return unless options.key?(:in) && options.key?(:at)

      raise ArgumentError, "async accepts in: or at:, not both."
    end

    module ClassMethods
      def async(**options)
        validate_options!(options, %i[queue in at], :async)
        Dex::AsyncWrapper.validate_schedule!(options)
        set(:async, **options)
      end
    end

    extend Dex::Concern

    def async(**options)
      self.class.validate_options!(options, %i[queue in at], :async)
      Dex::AsyncWrapper.validate_schedule!(options)
      Operation::AsyncProxy.new(self, **options)
    end
  end
end
