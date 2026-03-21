# frozen_string_literal: true

module Dex
  module ContractExport
    module_function

    def base_hash(source, contract) # rubocop:disable Metrics/MethodLength
      h = {}
      h[:name] = source.name if source&.name
      desc = source&.description
      h[:description] = desc if desc
      h[:params] = serialize_params(source, contract.params)
      h[:success] = TypeSerializer.to_string(contract.success) if contract.success
      h[:errors] = contract.errors unless contract.errors.empty?
      ctx = serialize_context(source)
      h[:context] = ctx unless ctx.empty?
      h
    end

    def build_json_schema(source, contract, section: :params, label: "contract") # rubocop:disable Metrics/MethodLength
      case section
      when :params then params_schema(source, contract)
      when :success then success_schema(source, contract)
      when :errors then errors_schema(source, contract)
      when :full then full_schema(source, contract, label: label)
      else
        raise ArgumentError,
          "unknown section: #{section.inspect}. Known: :params, :success, :errors, :full"
      end
    end

    def serialize_params(source, params)
      descs = source&.respond_to?(:prop_descriptions) ? source.prop_descriptions : {}
      params.each_with_object({}) do |(name, type), hash|
        entry = { type: TypeSerializer.to_string(type), required: prop_required?(source, name) }
        entry[:desc] = descs[name] if descs[name]
        hash[name] = entry
      end
    end

    def prop_required?(source, prop_name)
      return true unless source&.respond_to?(:literal_properties)

      prop = source.literal_properties.find { |p| p.name == prop_name }
      return true unless prop

      prop.required?
    end

    def serialize_context(source)
      source&.respond_to?(:context_mappings) ? source.context_mappings.presence || {} : {}
    end

    def params_schema(source, contract) # rubocop:disable Metrics/MethodLength
      descs = source&.respond_to?(:prop_descriptions) ? source.prop_descriptions : {}
      properties = {}
      required = []

      contract.params.each do |name, type|
        prop_desc = descs[name]
        schema = TypeSerializer.to_json_schema(type, desc: prop_desc)
        properties[name.to_s] = schema
        required << name.to_s if prop_required?(source, name)
      end

      result = { "$schema": "https://json-schema.org/draft/2020-12/schema", type: "object" }
      result[:title] = source.name if source&.name
      desc = source&.description
      result[:description] = desc if desc
      result[:properties] = properties unless properties.empty?
      result[:required] = required unless required.empty?
      result[:additionalProperties] = false
      result
    end

    def success_schema(source, contract)
      return {} unless contract.success

      schema = TypeSerializer.to_json_schema(contract.success)
      result = { "$schema": "https://json-schema.org/draft/2020-12/schema" }
      result[:title] = "#{source&.name} success" if source&.name
      result.merge(schema)
    end

    def errors_schema(source, contract)
      result = { "$schema": "https://json-schema.org/draft/2020-12/schema" }
      result[:title] = "#{source&.name} errors" if source&.name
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
      result[:title] = source.name if source&.name
      result[:description] = label
      result[:properties] = {
        params: params_schema(source, contract).except(:$schema),
        success: success_schema(source, contract).except(:$schema),
        errors: errors_schema(source, contract).except(:$schema)
      }
      result
    end

    private_class_method :serialize_params, :prop_required?, :serialize_context,
      :params_schema, :success_schema, :errors_schema, :full_schema
  end
end
