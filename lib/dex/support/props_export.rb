# frozen_string_literal: true

module Dex
  module PropsExport
    module_function

    def serialize_props(source)
      descs = source.prop_descriptions
      source.literal_properties.each_with_object({}) do |prop, hash|
        entry = { type: TypeSerializer.to_string(prop.type), required: prop.required? }
        entry[:desc] = descs[prop.name] if descs[prop.name]
        hash[prop.name] = entry
      end
    end

    def build_json_schema(source)
      descs = source.prop_descriptions
      properties = {}
      required = []

      source.literal_properties.each do |prop|
        schema = TypeSerializer.to_json_schema(prop.type, desc: descs[prop.name])
        properties[prop.name.to_s] = schema
        required << prop.name.to_s if prop.required?
      end

      result = { "$schema": "https://json-schema.org/draft/2020-12/schema" }
      result[:title] = source.name if source.name
      desc = source.description
      result[:description] = desc if desc
      result[:type] = "object"
      result[:properties] = properties unless properties.empty?
      result[:required] = required unless required.empty?
      result[:additionalProperties] = false
      result
    end
  end
end
