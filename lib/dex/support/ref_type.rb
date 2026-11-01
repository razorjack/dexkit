# frozen_string_literal: true

module Dex
  class RefType
    include Literal::Type

    # A ref prop's RefType, and whether the prop holds an Array of them.
    Shape = Data.define(:ref, :array)

    # The supported ref prop shapes: _Ref(M), _Nilable(_Ref(M)),
    # _Array(_Ref(M)), _Nilable(_Array(_Ref(M))), and
    # _Array(_Nilable(_Ref(M))). Returns a Shape for those and nil for any
    # other type. PropsSetup rejects a _Ref nested in anything else.
    def self.unwrap(type, array: false)
      case type
      when RefType then Shape.new(ref: type, array: array)
      when Literal::Types::NilableType then unwrap(type.type, array: array)
      when Literal::Types::ArrayType then unwrap(type.type, array: true) unless array
      end
    end

    def self.ref?(type)
      !unwrap(type).nil?
    end

    # True when a _Ref sits inside a type unwrap does not support, such as
    # _Set(_Ref(M)), _Array(_Array(_Ref(M))), or _Union(_Ref(M), String).
    def self.unsupported_nesting?(type)
      ref?(type) ? false : contains_ref?(type)
    end

    # True when a _Ref appears anywhere in type. Literal's composite types
    # keep their member types in instance variables under different names
    # (@type, @types, @key_type, @shape, ...), so this walks every one. A
    # _Deferred type stays opaque: its block is not evaluated.
    def self.contains_ref?(type)
      case type
      when RefType then true
      when Array, Set then type.any? { |member| contains_ref?(member) }
      when Hash then type.any? { |key, member| contains_ref?(key) || contains_ref?(member) }
      when Literal::Type
        type.instance_variables.any? { |ivar| contains_ref?(type.instance_variable_get(ivar)) }
      else false
      end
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
