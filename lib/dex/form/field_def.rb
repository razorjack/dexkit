# frozen_string_literal: true

module Dex
  class Form
    FIELD_DEFAULT_UNSET = Object.new.freeze

    FieldDef = Data.define(:name, :type, :desc, :required, :default) do
      def default? = !default.equal?(Dex::Form::FIELD_DEFAULT_UNSET)
    end

    class ValidationError < StandardError
      attr_reader :form

      def initialize(form)
        @form = form
        super("Validation failed: #{form.errors.full_messages.join(", ")}")
      end
    end
  end
end
