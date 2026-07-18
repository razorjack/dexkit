# frozen_string_literal: true

require_relative "kiosk/item"
require_relative "kiosk/dispatch"
require_relative "kiosk/manifest"

module Dex
  # The exposure layer: a declared, validated, actor-aware set of
  # operations and queries exposed to a caller population — an AI agent,
  # an MCP server, a public API, a CLI. The sole exposure boundary, with
  # exactly one return contract: Kiosk.call always returns Dex::Ok or
  # Dex::Err. Framework-neutral — rendering (RubyLLM tools, MCP, HTTP)
  # lives in adapters like Dex::Tool.
  class Kiosk
    extend Registry

    class << self
      # --- item DSL ---

      def operation(source, **options)
        _add_item(ItemBuilder.operation_item(self, source, **options))
      end

      def query(source, **options)
        _add_item(ItemBuilder.query_item(self, source, **options))
      end

      # Revokes an inherited (or own) item by external name.
      def remove(name)
        unless _effective_items.key?(name.to_s)
          raise ArgumentError,
            "#{self.name || "Dex::Kiosk"} cannot remove #{name.inspect} — no item with that " \
            "external name. Exposed: #{_effective_items.keys.map(&:inspect).join(", ")}."
        end

        _own_items[name.to_s] = :removed
        nil
      end

      # Kiosk-level public error codes — the only codes interceptors may
      # short-circuit with.
      def error(code, message)
        unless code.is_a?(Symbol) && message.is_a?(String)
          raise ArgumentError,
            "#{name || "Dex::Kiosk"} error expects a Symbol code and a String message, " \
            "got #{code.inspect}, #{message.inspect}."
        end
        if ItemBuilder::RESERVED_CODES.include?(code)
          raise ArgumentError,
            "#{name || "Dex::Kiosk"} cannot declare #{code.inspect} — it is a reserved " \
            "protocol code."
        end

        _own_errors[code] = message
        nil
      end

      # The interception primitive: runs between input preparation and
      # execution, on prepared canonical external data (IDs, never loaded
      # models). Nested parent-first outermost.
      def around_dispatch(&block)
        raise ArgumentError, "around_dispatch requires a block" unless block

        _own_interceptors << block
        nil
      end

      def explain(enabled)
        unless enabled == true || enabled == false
          raise ArgumentError, "explain expects true or false, got #{enabled.inspect}"
        end
        if enabled && _effective_items.key?("explain")
          raise ArgumentError,
            "#{name || "Dex::Kiosk"} already exposes an item named \"explain\" — the " \
            "reserved explain item cannot shadow it."
        end

        @_explain_enabled = enabled
        nil
      end

      # --- runtime API ---

      # ALWAYS returns Dex::Ok or Dex::Err — never raises for dispatch
      # conditions, never leaks unprojected data.
      def call(name, params: {})
        Dispatch.call(self, name, params)
      end

      # Visible items only — neutral, actor-specific, never cached. The
      # entire output passes Wire::Strict.
      def manifest
        Manifest.build(self)
      end

      # Unfiltered developer introspection.
      def items
        _effective_items.values
      end

      # --- internal resolution (inherited, reset-aware) ---

      def _effective_items
        resolved = {}
        _ancestry.each do |klass|
          own = klass.instance_variable_get(:@_kiosk_items)
          own&.each do |name, item|
            if item == :removed
              resolved.delete(name)
            else
              resolved[name] = item
            end
          end
        end
        resolved["explain"] = ItemBuilder.explain_item(self) if _explain_enabled?
        resolved
      end

      def _effective_errors
        _ancestry.each_with_object({}) do |klass, result|
          own = klass.instance_variable_get(:@_kiosk_errors)
          result.merge!(own) if own
        end
      end

      def _effective_interceptors
        _ancestry.flat_map do |klass|
          klass.instance_variable_get(:@_kiosk_interceptors) || []
        end
      end

      def _explain_enabled?
        klass = self
        while klass.respond_to?(:_explain_enabled?)
          value = klass.instance_variable_get(:@_explain_enabled)
          return value unless value.nil?

          klass = klass.superclass
        end
        false
      end

      private

      def _ancestry
        chain = []
        klass = self
        while klass && klass <= Dex::Kiosk
          chain.unshift(klass)
          klass = klass.superclass
        end
        chain
      end

      def _add_item(item)
        if _own_items.key?(item.name) && _own_items[item.name] != :removed
          raise ArgumentError,
            "#{name || "Dex::Kiosk"} already exposes #{item.name.inspect}. External names " \
            "must be unique within a kiosk; subclasses may redeclare them to override."
        end
        if item.name == "explain" && _explain_enabled?
          raise ArgumentError,
            "#{name || "Dex::Kiosk"} reserves \"explain\" (explain true is set). " \
            "Pick a different external name."
        end

        _own_items[item.name] = item
        item
      end

      def _own_items
        @_kiosk_items ||= {}
      end

      def _own_errors
        @_kiosk_errors ||= {}
      end

      def _own_interceptors
        @_kiosk_interceptors ||= []
      end
    end
  end
end
