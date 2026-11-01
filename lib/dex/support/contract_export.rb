# frozen_string_literal: true

module Dex
  # Contract → hash and JSON Schema for Operation and Func. A contract with
  # a source_class is always built from that class's props, so the params
  # section is the PropsExport projection Event and Query use.
  module ContractExport
    module_function

    def base_hash(source, contract) # rubocop:disable Metrics/MethodLength
      h = {}
      h[:name] = source.name if source.name
      desc = source.description
      h[:description] = desc if desc
      h[:params] = PropsExport.serialize_props(source)
      h[:success] = TypeSerializer.to_string(contract.success) if contract.success
      h[:errors] = contract.errors unless contract.errors.empty?
      ctx = source.context_mappings
      h[:context] = ctx unless ctx.empty?
      h
    end

    def build_json_schema(source, contract, section: :params, label: "contract") # rubocop:disable Metrics/MethodLength
      case section
      when :params then PropsExport.build_json_schema(source)
      when :success then success_schema(source, contract)
      when :errors then errors_schema(source, contract)
      when :full then full_schema(source, contract, label: label)
      else
        raise ArgumentError,
          "unknown section: #{section.inspect}. Known: :params, :success, :errors, :full"
      end
    end

    def success_schema(source, contract)
      return {} unless contract.success

      schema = TypeSerializer.to_json_schema(contract.success)
      result = { "$schema": "https://json-schema.org/draft/2020-12/schema" }
      result[:title] = "#{source.name} success" if source.name
      result.merge(schema)
    end

    def errors_schema(source, contract)
      result = { "$schema": "https://json-schema.org/draft/2020-12/schema" }
      result[:title] = "#{source.name} errors" if source.name
      result[:type] = "object"

      properties = {}
      contract.errors.each do |code|
        properties[code.to_s] = {
          type: "object",
          properties: {
            code: { const: code.to_s },
            message: { type: "string" },
            details: { type: "object" }
          }
        }
      end
      result[:properties] = properties unless properties.empty?
      result
    end

    def full_schema(source, contract, label:)
      result = { "$schema": "https://json-schema.org/draft/2020-12/schema" }
      result[:title] = source.name if source.name
      result[:description] = label
      result[:properties] = {
        params: PropsExport.build_json_schema(source).except(:$schema),
        success: success_schema(source, contract).except(:$schema),
        errors: errors_schema(source, contract).except(:$schema)
      }
      result
    end

    private_class_method :success_schema, :errors_schema, :full_schema
  end
end
