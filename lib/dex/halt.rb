# frozen_string_literal: true

module Dex
  Halt = Struct.new(:type, :value, :error_code, :error_message, :error_details, keyword_init: true) do
    def success? = type == :success
    def error? = type == :error
  end
end
