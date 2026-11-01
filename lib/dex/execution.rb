# frozen_string_literal: true

module Dex
  class Execution
    attr_reader :operation, :id, :meta
    attr_accessor :trace_id

    def initialize(operation, id: nil, id_prefix: "op_", meta: nil)
      @operation = operation
      @id = id || Dex::Id.generate(id_prefix)
      @meta = Dex::Deep.frozen_copy(meta || {})
    end
  end
end
