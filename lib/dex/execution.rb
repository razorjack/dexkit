# frozen_string_literal: true

module Dex
  class Execution
    attr_reader :operation, :id
    attr_accessor :record_id, :trace_id

    def initialize(operation, id: nil, record_id: nil)
      @operation = operation
      # "op_" prefix: Handlers pre-set id via @_dex_execution_id with "hd_" prefix
      @id = id || Dex::Id.generate("op_")
      @record_id = record_id
    end
  end
end
