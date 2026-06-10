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
        options[:reader] = :public unless options.key?(:reader)
        if type.is_a?(Dex::RefType) && !block
          ref = type
          block = ->(v) { ref.coerce(v) }
        end
        super(name, type, kind, **options, &block)
      end

      def prop?(name, type, kind = :keyword, desc: nil, **options, &block)
        options[:default] = nil unless options.key?(:default)
        if type.is_a?(Dex::RefType) && !block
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

      def _Ref(model_class, lock: false) # rubocop:disable Naming/MethodName
        Dex::RefType.new(model_class, lock: lock)
      end

      private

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
