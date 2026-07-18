# frozen_string_literal: true

module Dex
  class Operation
    module Export
      module_function

      def build_hash(source, contract) # rubocop:disable Metrics/MethodLength
        h = ContractExport.base_hash(source, contract)
        h[:guards] = contract.guards unless contract.guards.empty?
        h[:error_definitions] = contract.error_definitions unless contract.error_definitions.empty?
        h[:authorization] = contract.authorization
        h[:annotations] = contract.annotations unless contract.annotations.empty?
        h[:pipeline] = source.pipeline.layers.map(&:name) if source
        h[:settings] = serialize_settings(source) if source
        h
      end

      def build_json_schema(source, contract, section: :params)
        ContractExport.build_json_schema(source, contract, section: section, label: "Operation contract")
      end

      def serialize_settings(source)
        settings = {}

        tx_s = source.settings_for(:transaction)
        settings[:transaction] = { enabled: tx_s.fetch(:enabled, true) }

        settings
      end

      private_class_method :serialize_settings
    end
  end
end
