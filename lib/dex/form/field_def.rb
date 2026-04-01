# frozen_string_literal: true

module Dex
  class Form
    FIELD_DEFAULT_UNSET = Object.new.freeze

    FieldDef = Data.define(:name, :type, :desc, :required, :default) do
      def default? = !default.equal?(Dex::Form::FIELD_DEFAULT_UNSET)
    end
  end
end
