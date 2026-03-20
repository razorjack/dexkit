# frozen_string_literal: true

module Dex
  class Execution
    attr_reader :operation, :id, :meta
    attr_accessor :trace_id

    def initialize(operation, id: nil, meta: nil, ticketed: false)
      @operation = operation
      # "op_" prefix: Handlers pre-set id via @_dex_execution_id with "hd_" prefix
      @id = id || Dex::Id.generate("op_")
      @ticketed = ticketed
      @meta = deep_copy(meta || {}).freeze
    end

    def ticketed?
      @ticketed
    end

    private

    def deep_copy(obj)
      case obj
      when Hash
        obj.each_with_object({}) { |(k, v), h| h[k] = deep_copy(v) }.freeze
      when Array
        obj.map { |v| deep_copy(v) }.freeze
      when String
        obj.frozen? ? obj : obj.dup.freeze
      else
        obj
      end
    end
  end
end
