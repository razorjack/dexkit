# frozen_string_literal: true

module Dex
  class Webhook
    # Static introspection for a concrete webhook class: props with their
    # payload paths and types, route values, source, execution mode,
    # disposition codes, and the dedup stance.
    class Contract < Data.define(:source_class)
      def to_h
        klass = source_class
        result = {}
        result[:name] = klass.name if klass.name
        desc = klass.description
        result[:description] = desc if desc
        result[:source] = klass._webhook_source
        on_values = klass._webhook_on_values
        result[:on] = on_values.dup unless on_values.empty?
        result[:props] = props_hash
        discard_codes = klass._webhook_discard_codes
        result[:discard] = discard_codes.dup unless discard_codes.empty?
        failure_codes = klass._webhook_failure_codes
        result[:failure] = failure_codes.dup unless failure_codes.empty?
        result[:dedup] = klass._webhook_dedup ? klass._webhook_dedup[:kind] == :block : nil
        result[:mode] = klass._webhook_mode
        queue = klass._webhook_queue
        result[:queue] = queue if queue
        retry_config = klass._webhook_retry_config
        result[:retries] = retry_config[:count] if retry_config
        result.compact
      end

      # JSON Schema for the *normalized extracted props* — the shape
      # perform sees — with each property carrying an x-dex-at extension
      # recording its payload path. A foreign-document schema is
      # deliberately not offered: we don't own the provider's schema and
      # won't pretend to.
      def to_json_schema(section: :props)
        unless section == :props
          raise ArgumentError,
            "unknown section: #{section.inspect}. Webhook schemas describe the normalized " \
            "extracted props only — use section: :props."
        end

        schema = Dex::PropsExport.build_json_schema(source_class)
        properties = schema[:properties]
        properties&.each do |name, property|
          path = source_class._webhook_prop_path(name.to_sym)
          property[:"x-dex-at"] = Extraction.render_path(path)
        end
        schema
      end

      def props_hash
        klass = source_class
        Dex::PropsExport.serialize_props(klass).each_with_object({}) do |(name, entry), hash|
          hash[name] = entry.merge(at: Extraction.render_path(klass._webhook_prop_path(name)))
        end
      end
    end
  end
end
