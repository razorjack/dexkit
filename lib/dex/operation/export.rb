# frozen_string_literal: true

module Dex
  class Operation
    module Export
      module_function

      def build_hash(source, contract) # rubocop:disable Metrics/MethodLength
        h = ContractExport.base_hash(source, contract)
        h[:guards] = contract.guards unless contract.guards.empty?
        h[:pipeline] = source.pipeline.layers.map(&:name) if source
        h[:settings] = _serialize_settings(source) if source
        h
      end

      def build_json_schema(source, contract, section: :params)
        ContractExport.build_json_schema(source, contract, section: section, label: "Operation contract")
      end

      def _serialize_settings(source)
        settings = {}

        tx_s = source.settings_for(:transaction)
        settings[:transaction] = { enabled: tx_s.fetch(:enabled, true) }

        settings
      end

      private_class_method :_serialize_settings
    end
  end
end
