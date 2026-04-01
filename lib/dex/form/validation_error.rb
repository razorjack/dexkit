# frozen_string_literal: true

module Dex
  class Form
    class ValidationError < StandardError
      attr_reader :form

      def initialize(form)
        @form = form
        super("Validation failed: #{form.errors.full_messages.join(", ")}")
      end
    end
  end
end
