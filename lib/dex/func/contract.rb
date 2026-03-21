# frozen_string_literal: true

module Dex
  class Func
    Contract = Data.define(:params, :success, :errors) do
      attr_reader :source_class

      def initialize(params:, success:, errors:, source_class: nil)
        @source_class = source_class
        super(params: params, success: success, errors: errors)
      end

      def to_h
        if @source_class
          Func::Export.build_hash(@source_class, self)
        else
          super
        end
      end

      def to_json_schema(**options)
        unless @source_class
          raise ArgumentError, "to_json_schema requires a source_class (use FuncClass.contract.to_json_schema)"
        end

        Func::Export.build_json_schema(@source_class, self, **options)
      end
    end
  end
end
