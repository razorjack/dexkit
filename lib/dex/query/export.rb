# frozen_string_literal: true

module Dex
  class Query
    module Export
      module_function

      def build_hash(source)
        h = {}
        h[:name] = source.name if source.name
        desc = source.description
        h[:description] = desc if desc
        h[:props] = PropsExport.serialize_props(source)
        ctx = source.context_mappings
        h[:context] = ctx unless ctx.empty?
        h[:filters] = source.filters unless source.filters.empty?
        h[:sorts] = source.sorts unless source.sorts.empty?
        h
      end

      def build_json_schema(source)
        PropsExport.build_json_schema(source)
      end
    end
  end
end
