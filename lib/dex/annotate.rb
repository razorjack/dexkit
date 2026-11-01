# frozen_string_literal: true

module Dex
  # Class-level metadata: JSON-safe validated, deep-frozen,
  # inherited-merged. Flows into authorization checks/scope requests and
  # contract exports. Never auto-enters public manifests — Kiosk items
  # declare their own annotations explicitly.
  module Annotate
    def annotate(**values)
      raise ArgumentError, "annotate requires at least one key, e.g. annotate destructive: true" if values.empty?

      normalized = begin
        Dex::Wire::Strict.call(values)
      rescue Dex::Wire::UnsafeValue => e
        raise ArgumentError, "annotate values must be JSON-safe: #{e.message}"
      end

      symbolized = normalized.to_h { |key, value| [key.to_sym, value] }
      _annotations_own.merge!(symbolized)
      Dex::Deep.freeze!(symbolized)
      nil
    end

    def annotations
      parent = superclass.respond_to?(:annotations) ? superclass.annotations : {}
      parent.merge(_annotations_own).freeze
    end

    private

    def _annotations_own
      @_annotations_own ||= {}
    end
  end
end
