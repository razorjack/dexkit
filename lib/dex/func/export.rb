# frozen_string_literal: true

module Dex
  class Func
    module Export
      module_function

      def build_hash(source, contract)
        ContractExport.base_hash(source, contract)
      end

      def build_json_schema(source, contract, section: :params)
        ContractExport.build_json_schema(source, contract, section: section, label: "Func contract")
      end
    end
  end
end
