# frozen_string_literal: true

module Dex
  class Kiosk
    # Builds the actor-specific manifest: visible items only, schemas
    # derived from the projections, everything passed through
    # Wire::Strict. Never cached — visibility is a per-principal answer.
    module Manifest
      module_function

      def build(kiosk)
        items = kiosk._effective_items.values.filter_map do |item|
          next unless Dispatch.visible?(kiosk, item, nil)

          entry(kiosk, item)
        end

        Dex::Wire::Strict.call({
          kiosk: kiosk.name,
          description: kiosk.description,
          items: items
        }.compact)
      end

      def entry(kiosk, item)
        case item.kind
        when :operation then operation_entry(item)
        when :query then query_entry(item)
        when :explain then explain_entry
        end
      end

      def operation_entry(item)
        {
          name: item.name,
          kind: "operation",
          description: item.source.description,
          params: params_schema(item.source, item.params),
          returns: returns_schema(item),
          errors: item.errors.map { |code, projection| { code: code.to_s, message: projection[:message] } },
          annotations: item.annotations
        }.compact
      end

      def query_entry(item)
        record_schema = returns_schema(item)
        {
          name: item.name,
          kind: "query",
          description: item.source.respond_to?(:description) ? item.source.description : nil,
          params: query_params_schema(item),
          returns: envelope_schema(record_schema),
          annotations: item.annotations
        }.compact
      end

      def explain_entry
        {
          name: "explain",
          kind: "explain",
          description: "Preflight an item: is it visible, authorized, and callable with these params?",
          params: {
            type: "object",
            properties: {
              name: { type: "string", description: "The external item name" },
              params: { type: "object", description: "Candidate params for the item" }
            },
            required: ["name"]
          }
        }
      end

      def params_schema(source, projection)
        descriptions = source.respond_to?(:prop_descriptions) ? source.prop_descriptions : {}
        properties = {}
        required = []

        source.literal_properties.each do |prop|
          next unless projection.include?(prop.name)

          properties[prop.name] = Dex::TypeSerializer.to_json_schema(
            prop.type, desc: descriptions[prop.name]
          )
          required << prop.name.to_s unless prop.type.is_a?(Literal::Types::NilableType) || prop.default?
        end

        schema = { type: "object", properties: properties }
        schema[:required] = required unless required.empty?
        schema
      end

      def query_params_schema(item)
        source = item.source
        schema = params_schema(source, item.params)
        sorts = item.only_sorts || source._sort_registry.keys
        unless sorts.empty?
          schema[:properties][:sort] = {
            type: "string",
            description: "Sort by: #{sorts.join(", ")} (prefix with \"-\" for descending)"
          }
        end
        schema[:properties][:limit] = {
          type: "integer", description: "Page size (default and max: #{item.limit})"
        }
        schema[:properties][:offset] = {
          type: "integer", description: "Offset (max: #{item.max_offset})"
        }
        schema
      end

      def returns_schema(item)
        return nil unless item.returns

        Dex::TypeSerializer.to_json_schema(item.returns)
      end

      def envelope_schema(record_schema)
        {
          type: "object",
          properties: {
            records: { type: "array", items: record_schema || { type: "object" } },
            total: { type: %w[integer null] },
            limit: { type: "integer" },
            offset: { type: "integer" }
          }
        }
      end
    end
  end
end
