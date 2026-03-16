# frozen_string_literal: true

module Dex
  class Operation
    Contract = Data.define(:params, :success, :errors, :guards) do
      attr_reader :source_class

      def initialize(params:, success:, errors:, guards:, source_class: nil)
        @source_class = source_class
        super(params: params, success: success, errors: errors, guards: guards)
      end

      def to_h
        if @source_class
          Operation::Export.build_hash(@source_class, self)
        else
          super
        end
      end

      def to_json_schema(**options)
        unless @source_class
          raise ArgumentError, "to_json_schema requires a source_class (use OperationClass.contract.to_json_schema)"
        end

        Operation::Export.build_json_schema(@source_class, self, **options)
      end
    end
  end
end
