# frozen_string_literal: true

require_relative "layer"
require_relative "layer/result"

module Dex
  class Func
    RESERVED_PROP_NAMES = %i[call call! perform meta initialize props_to_h].to_set.freeze

    include Executable
    include PropsSetup
    include TypeCoercion
    include ContextSetup

    extend Registry

    class << self
      def use(*)
        raise NoMethodError,
          "Dex::Func does not support pipeline customization. " \
          "If you need layers (transactions, callbacks, etc.), use Dex::Operation instead."
      end

      def contract
        Contract.new(
          params: _contract_params,
          success: Layer::Result.success_type(self),
          errors: Layer::Result.declared_errors(self),
          source_class: self
        )
      end

      def export(format: :hash, **options)
        unless %i[hash json_schema].include?(format)
          raise ArgumentError, "unknown format: #{format.inspect}. Known: :hash, :json_schema"
        end

        sorted = registry.sort_by(&:name)
        sorted.map do |klass|
          case format
          when :hash then klass.contract.to_h
          when :json_schema then klass.contract.to_json_schema(**options)
          end
        end
      end

      def call(**kwargs)
        new(**kwargs).call
      end

      def call!(**kwargs)
        new(**kwargs).call!
      end

      # call_serialized is provided by Dex::TypeCoercion::ClassMethods.

      private

      def _contract_params
        return {} unless respond_to?(:literal_properties)

        literal_properties.each_with_object({}) do |prop, hash|
          hash[prop.name] = prop.type
        end
      end
    end

    # Bootstrap pipeline before `use` is locked out.
    # Executable gives us an empty pipeline; we add Result directly.
    pipeline.add(:result, layer: Layer::Result)
    extend Layer::Result::DSL
    include Layer::Result::InstanceMethods

    def perform(*, **)
    end

    def self.method_added(method_name)
      super
      return unless method_name == :perform

      private :perform
    end

    private :perform

    def meta(**)
      raise NoMethodError,
        "Dex::Func does not support meta. " \
        "meta passes data to pipeline layers, but Func has no layers that read it. " \
        "If you need meta, use Dex::Operation instead."
    end

    include Match

    private

    def _id_prefix = "fn_"
  end
end

require_relative "func/export"
require_relative "func/contract"
