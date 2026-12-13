# frozen_string_literal: true

module Dex
  # Human-readable class description, inherited by subclasses. Exports,
  # explain, and Kiosk manifests include it.
  module Description
    def description(text = nil)
      if text.nil?
        return @_description if defined?(@_description)

        superclass.respond_to?(:description) ? superclass.description : nil
      else
        raise ArgumentError, "description must be a String, got #{text.inspect}" unless text.is_a?(String)

        @_description = Dex::Deep.frozen_copy(text)
      end
    end
  end
end
