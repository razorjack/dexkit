# frozen_string_literal: true

require_relative "layer"
require_relative "layer/result"

module Dex
  class Func
    RESERVED_PROP_NAMES = %i[call call! perform meta initialize props_to_h].to_set.freeze

    include Executable
    include Executable::Callable
    include PropsSetup
    include TypeCoercion
    include ContextSetup

    extend Registry
    extend Registry::Export
    extend Description

    class << self
      def use(*)
        raise NoMethodError,
          "Dex::Func does not support pipeline customization. " \
          "If you need layers (transactions, callbacks, etc.), use Dex::Operation instead."
      end

      def contract
        Contract.new(
          params: literal_properties.to_h { |prop| [prop.name, prop.type] }.freeze,
          success: Layer::Result.success_type(self),
          errors: Layer::Result.declared_errors(self).freeze,
          source_class: self
        )
      end

      private

      def _export_as(format, **options)
        (format == :hash) ? contract.to_h : contract.to_json_schema(**options)
      end
    end

    # Bootstrap pipeline before `use` is locked out.
    # Executable gives us an empty pipeline; we add Result directly.
    pipeline.add(:result, layer: Layer::Result)
    extend Layer::Result::DSL
    include Layer::Result::InstanceMethods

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
