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

    module ClassMethods
      def prop(name, type, kind = :keyword, desc: nil, **options, &block)
        if const_defined?(:RESERVED_PROP_NAMES) && self::RESERVED_PROP_NAMES.include?(name)
          raise ArgumentError, "Property :#{name} is reserved."
        end
        if !desc.nil?
          raise ArgumentError, "desc: must be a String, got #{desc.class}" unless desc.is_a?(String)

          _prop_desc_own[name] = desc
        elsif superclass.respond_to?(:prop_descriptions) && superclass.prop_descriptions.key?(name)
          _prop_desc_own[name] = nil
        end
        _validate_prop_type!(name, type)
        _reject_unsupported_lock_ref!(name, type)
        _validate_scoped_ref!(name, type, block)
        options[:reader] = :public unless options.key?(:reader)
        if Dex::RefType.ref?(type) && !block && _resolver_coerced_refs?
          prop_name = name
          prop_type = type
          block = ->(v) { Dex::Authorize::RefResolver.coerce(self, prop_name, prop_type, v) }
        elsif type.is_a?(Dex::RefType) && !block
          ref = type
          block = ->(v) { ref.coerce(v) }
        end
        super(name, type, kind, **options, &block)
      end

      def prop?(name, type, kind = :keyword, desc: nil, **options, &block)
        # Validate the raw type before _Nilable wrapping hides a bad value
        # or the RefType.
        _validate_prop_type!(name, type)
        _reject_unsupported_lock_ref!(name, type)
        options[:default] = nil unless options.key?(:default)
        if type.is_a?(Dex::RefType) && !block && !_resolver_coerced_refs?
          ref = type
          block = ->(v) { v.nil? ? v : ref.coerce(v) }
        end
        # desc passes through so prop applies its validation and inheritance
        # rules exactly once — handling it here too clobbered the stored desc
        # when the prop overrode an inherited one.
        prop(name, _Nilable(type), kind, desc: desc, **options, &block)
      end

      def prop_descriptions
        parent = superclass.respond_to?(:prop_descriptions) ? superclass.prop_descriptions : {}
        parent.merge(_prop_desc_own).compact
      end

      def _Ref(model_class, **options) # rubocop:disable Naming/MethodName
        Dex::RefType.new(model_class, **options)
      end

      private

      # A prop type must implement === (Class, Module, Range, Regexp, Literal
      # type, RefType, ...). Literal VALUES (123, "x", :sym, true/false) are a
      # common mistake - they "work" via equality but silently accept only
      # that one value. Reject them at declaration with a prescriptive message.
      def _validate_prop_type!(name, type)
        if type.nil?
          raise ArgumentError,
            "Property :#{name} was given no type (nil). Pass a type such as " \
            "String, Integer, _Nilable(String), or a Range/Regexp."
        end

        return unless _literal_prop_value?(type)

        raise ArgumentError,
          "Property :#{name} expects a type (Class, Literal type, Range, Regexp - " \
          "anything implementing ===), got the literal value #{type.inspect} " \
          "(#{type.class}). Did you mean #{_suggest_prop_type(type)}?"
      end

      def _literal_prop_value?(type)
        type.is_a?(Numeric) || type.is_a?(String) || type.is_a?(Symbol) ||
          type.equal?(true) || type.equal?(false)
      end

      def _suggest_prop_type(type)
        case type
        when Integer then "_Integer or Integer"
        when Float then "_Float or Float"
        when String then "_String or String"
        when Symbol then "_Symbol or Symbol"
        when true, false then "_Boolean"
        else type.class.to_s
        end
      end

      # Row locks are acquired when the operation's transaction opens, so
      # lock-flagged refs only make sense on classes with a transaction
      # pipeline. Only Dex::Operation opts in via SUPPORTS_LOCKED_REFS.
      def _reject_unsupported_lock_ref!(name, type)
        return unless _locked_ref_type?(type)
        return if const_defined?(:SUPPORTS_LOCKED_REFS) && self::SUPPORTS_LOCKED_REFS

        raise ArgumentError,
          "Property :#{name} uses _Ref(lock: true), which is only supported on " \
          "Dex::Operation props - row locks are acquired when the operation's " \
          "transaction opens, and #{self.name || self} has no transaction pipeline."
      end

      def _locked_ref_type?(type)
        return type.lock if type.is_a?(Dex::RefType)
        return _locked_ref_type?(type.type) if type.respond_to?(:type)

        false
      end

      # Classes with resolver-coerced refs (Operation) route every ref
      # prop — direct, nilable, or array-wrapped — through
      # Dex::Authorize::RefResolver so scoped resolution and call-time
      # replacement have one code path.
      def _resolver_coerced_refs?
        const_defined?(:SUPPORTS_SCOPED_REFS) && self::SUPPORTS_SCOPED_REFS
      end

      def _scoped_ref_type(type)
        return type if type.is_a?(Dex::RefType) && type.scope
        return _scoped_ref_type(type.type) if type.respond_to?(:type)

        nil
      end

      def _validate_scoped_ref!(name, type, block)
        scoped = _scoped_ref_type(type)
        return unless scoped

        unless _resolver_coerced_refs?
          raise ArgumentError,
            "Property :#{name} uses _Ref(scope: :authorized), which is only supported on " \
            "Dex::Operation props — scoped resolution runs through the authorization evaluator, " \
            "and #{self.name || self} has no evaluator."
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
