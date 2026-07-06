# frozen_string_literal: true

module Dex
  class RefType
    include Literal::Type

    # True when the type is a RefType, possibly wrapped (e.g. _Nilable(_Ref(...))).
    def self.ref?(type)
      return true if type.is_a?(RefType)
      return ref?(type.type) if type.respond_to?(:type)

      false
    end

    attr_reader :model_class, :lock

    def initialize(model_class, lock: false)
      if lock && !model_class.respond_to?(:lock)
        raise ArgumentError, "_Ref(lock: true) requires a model class that responds to .lock"
      end

      @model_class = model_class
      @lock = lock
    end

    def ===(value)
      value.is_a?(@model_class)
    end

    def >=(other, context: nil)
      other.is_a?(RefType) && other.model_class <= @model_class
    end

    def coerce(value)
      return value if value.is_a?(@model_class)
      return value if value.nil?

      # Never locks here: coerce runs during new(...), before the pipeline
      # opens its transaction. Lock-flagged refs are locked inside the
      # transaction by Layer::Transaction instead.
      @model_class.find(value)
    end

    def inspect
      @lock ? "_Ref(#{@model_class}, lock: true)" : "_Ref(#{@model_class})"
    end
  end
end
