# frozen_string_literal: true

module Dex
  # Shared prop DSL for Operation and Event.
  #
  # Wraps Literal::Properties' prop/prop? with three Dex-specific behaviors:
  #   1. Reserved name validation — each class defines RESERVED_PROP_NAMES
  #   2. reader: :public by default (Literal defaults to private)
  #   3. Automatic RefType coercion — _Ref(Model) props auto-coerce IDs to records
  module PropsSetup
    extend Dex::Concern

    def self.included(base)
      base.extend(Literal::Properties)
      base.extend(Literal::Types)
      super
    end

    # A declared type must implement === (Class, Module, Range, Regexp,
    # Literal type, RefType, ...). Literal VALUES (123, "x", :sym,
    # true/false) are a common mistake - they "work" via equality but
    # silently accept only that one value. Shared by prop and success.
    def self.validate_type!(type, subject)
      if type.nil?
        raise ArgumentError,
          "#{subject} was given no type (nil). Pass a type such as " \
          "String, Integer, _Nilable(String), or a Range/Regexp."
      end

      return unless literal_value?(type)

      raise ArgumentError,
        "#{subject} expects a type (Class, Literal type, Range, Regexp - " \
        "anything implementing ===), got the literal value #{type.inspect} " \
        "(#{type.class}). Did you mean #{suggest_type(type)}?"
    end

    def self.literal_value?(type)
      type.is_a?(Numeric) || type.is_a?(String) || type.is_a?(Symbol) ||
        type.equal?(true) || type.equal?(false)
    end

    def self.suggest_type(type)
      case type
      when Integer then "_Integer or Integer"
      when Float then "_Float or Float"
      when String then "_String or String"
      when Symbol then "_Symbol or Symbol"
      when true, false then "_Boolean"
      else type.class.to_s
      end
    end

    private_class_method :literal_value?, :suggest_type

    # Reads a declared prop the way the class reads it: through its reader
    # method, whatever its visibility (so an overridden reader still
    # applies), or from the instance variable when declared reader: false.
    # Framework code that consumes prop values goes through here, so
    # `reader: :private` props work everywhere. prop is a
    # Literal::Property or a declared prop name.
    def self.read(instance, prop)
      prop = instance.class.literal_properties[prop] unless prop.is_a?(Literal::Property)
      if prop.reader
        instance.send(prop.name)
      else
        instance.instance_variable_get(:"@#{prop.name}")
      end
    end

    module ClassMethods
      def prop(name, type, kind = :keyword, desc: nil, **options, &block)
        if const_defined?(:RESERVED_PROP_NAMES) && self::RESERVED_PROP_NAMES.include?(name)
          raise ArgumentError, "Property :#{name} is reserved."
        end
        if !desc.nil? && !desc.is_a?(String)
          raise ArgumentError, "desc: must be a String, got #{desc.class}"
        end
        _validate_prop_type!(name, type)
        _validate_ref_shape!(name, type)
        _reject_unsupported_lock_ref!(name, type)
        _validate_scoped_ref!(name, type, block)
        options[:reader] = :public unless options.key?(:reader)
        block ||= _ref_coercion(name, type)
        result = super(name, type, kind, **options, &block)

        # Published only once Literal has accepted the prop, so a rejected
        # redeclaration keeps the previous description.
        if !desc.nil?
          _prop_desc_own[name] = Dex::Deep.frozen_copy(desc)
        elsif superclass.respond_to?(:prop_descriptions) && superclass.prop_descriptions.key?(name)
          _prop_desc_own[name] = nil
        end
        result
      end

      def prop?(name, type, kind = :keyword, desc: nil, **options, &block)
        # Validate the raw type before _Nilable wrapping hides a bad value.
        _validate_prop_type!(name, type)
        options[:default] = nil unless options.key?(:default)
        # desc passes through so prop applies its validation and inheritance
        # rules exactly once — handling it here too clobbered the stored desc
        # when the prop overrode an inherited one.
        prop(name, _Nilable(type), kind, desc: desc, **options, &block)
      end

      def prop_descriptions
        parent = superclass.respond_to?(:prop_descriptions) ? superclass.prop_descriptions : {}
        parent.merge(_prop_desc_own).compact.freeze
      end

      def _Ref(model_class, **options) # rubocop:disable Naming/MethodName
        Dex::RefType.new(model_class, **options)
      end

      private

      def _validate_prop_type!(name, type)
        PropsSetup.validate_type!(type, "Property :#{name}")
      end

      def _validate_ref_shape!(name, type)
        return unless Dex::RefType.unsupported_nesting?(type)

        raise ArgumentError,
          "Property :#{name} nests _Ref inside #{type.inspect}. A _Ref prop is _Ref(Model), " \
          "optionally wrapped in _Nilable and/or one _Array."
      end

      # Ref props coerce IDs to records in every supported shape. Classes
      # with resolver-coerced refs (Operation) route them through
      # Dex::Authorize::RefResolver so scoped resolution and call-time
      # replacement have one code path; the rest find by ID directly.
      def _ref_coercion(name, type)
        shape = Dex::RefType.unwrap(type)
        return unless shape

        if _resolver_coerced_refs?
          ->(v) { Dex::Authorize::RefResolver.coerce(self, name, type, v) }
        elsif shape.array
          ref = shape.ref
          ->(v) { v.is_a?(Array) ? v.map { |element| ref.coerce(element) } : v }
        else
          ref = shape.ref
          ->(v) { ref.coerce(v) }
        end
      end

      # Row locks are acquired when the operation's transaction opens, so
      # lock-flagged refs only make sense on classes with a transaction
      # pipeline. Only Dex::Operation opts in via SUPPORTS_LOCKED_REFS.
      def _reject_unsupported_lock_ref!(name, type)
        return unless Dex::RefType.unwrap(type)&.ref&.lock
        return if const_defined?(:SUPPORTS_LOCKED_REFS) && self::SUPPORTS_LOCKED_REFS

        raise ArgumentError,
          "Property :#{name} uses _Ref(lock: true), which is only supported on " \
          "Dex::Operation props - row locks are acquired when the operation's " \
          "transaction opens, and #{Dex.label(self)} has no transaction pipeline."
      end

      def _resolver_coerced_refs?
        const_defined?(:SUPPORTS_SCOPED_REFS) && self::SUPPORTS_SCOPED_REFS
      end

      def _validate_scoped_ref!(name, type, block)
        scoped = Dex::RefType.unwrap(type)&.ref
        return unless scoped&.scope

        unless _resolver_coerced_refs?
          raise ArgumentError,
            "Property :#{name} uses _Ref(scope: :authorized), which is only supported on " \
            "Dex::Operation props — scoped resolution runs through the authorization evaluator, " \
            "and #{Dex.label(self)} has no evaluator."
        end

        if block
          raise ArgumentError,
            "Property :#{name} declares both scope: :authorized and a custom coercion block. " \
            "A custom block replaces scoped resolution entirely, silently bypassing the " \
            "principal's scope — remove the block or the scope."
        end

        if self.name.nil? && scoped.action.nil?
          raise ArgumentError,
            "Property :#{name} uses _Ref(scope: :authorized) on an anonymous class, so no " \
            "action can be derived. Pass to: on the ref (e.g. _Ref(#{scoped.model_class}, " \
            "scope: :authorized, to: :show))."
        end
      end

      def _prop_optional?(name)
        prop = literal_properties.find { |p| p.name == name }
        prop&.type.is_a?(Literal::Types::NilableType) || false
      end

      def _prop_desc_own
        @_prop_desc_own ||= {}
      end
    end
  end
end
