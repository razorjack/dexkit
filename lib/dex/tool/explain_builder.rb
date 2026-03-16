# frozen_string_literal: true

module Dex
  module Tool
    module_function

    def build_explain_tool
      Class.new(RubyLLM::Tool) do
        define_method(:name) { "dex_explain" }
        define_method(:description) { "Check if an operation can be executed with given params, without running it." }
        define_method(:params_schema) do
          {
            "$schema": "https://json-schema.org/draft/2020-12/schema",
            type: "object",
            properties: {
              "operation" => { type: "string", description: "Operation class name (e.g. 'Order::Place')" },
              "params" => { type: "object", description: "Params to check" }
            },
            required: ["operation"],
            additionalProperties: false
          }
        end

        define_method(:execute) do |operation:, params: {}|
          op_class = Dex::Operation.registry.find { |klass| klass.name == operation }
          return { error: "unknown_operation", message: "Operation '#{operation}' not found in registry" } unless op_class

          coerced = params.transform_keys(&:to_sym)
          info = op_class.explain(**coerced)
          {
            callable: info[:callable],
            guards: info[:guards],
            once: info[:once],
            lock: info[:lock]
          }
        end
      end.new
    end

    private_class_method :build_explain_tool
  end
end
