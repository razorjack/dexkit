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

    SCOPE_OPTION_KEYS = %i[action scope_name scope_type policy namespace].freeze

    attr_reader :model_class, :lock, :scope, :action, :scope_name, :scope_type, :policy, :namespace

    def initialize(model_class, lock: false, scope: nil, to: nil, scope_name: nil,
      scope_type: nil, with: nil, namespace: nil)
      if lock && !model_class.respond_to?(:lock)
        raise ArgumentError, "_Ref(lock: true) requires a model class that responds to .lock"
      end
      unless scope.nil? || scope == :authorized
        raise ArgumentError,
          "_Ref scope: must be :authorized, got #{scope.inspect}. " \
          "Omit scope: for an unscoped ref."
      end

      @model_class = model_class
      @lock = lock
      @scope = scope
      @action = to.nil? ? nil : Dex::Authorize.normalize_action(to, "_Ref")
      @scope_name = scope_name
      @scope_type = scope_type
      @policy = with
      @namespace = namespace

      return if scope

      extras = SCOPE_OPTION_KEYS.select { |key| public_send(key) }
      unless extras.empty?
        raise ArgumentError,
          "_Ref options #{extras.map(&:inspect).join(", ")} require scope: :authorized."
      end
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
      options = []
      options << "lock: true" if @lock
      options << "scope: :authorized" if @scope
      options.empty? ? "_Ref(#{@model_class})" : "_Ref(#{@model_class}, #{options.join(", ")})"
    end
  end
end
