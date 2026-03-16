# frozen_string_literal: true

module Dex
  module Tool
    module_function

    def build_tool(operation_class)
      op = operation_class
      schema = op.contract.to_json_schema
      tool_description = tool_description_for(op)

      Class.new(RubyLLM::Tool) do
        define_method(:name) { "dex_#{op.name.gsub("::", "_").downcase}" }
        define_method(:description) { tool_description }
        define_method(:params_schema) { schema }

        define_method(:execute) do |**params|
          coerced = params.transform_keys(&:to_sym)
          result = op.new(**coerced).safe.call
          case result
          when Dex::Operation::Ok
            value = result.value
            value.respond_to?(:as_json) ? value.as_json : value
          when Dex::Operation::Err
            { error: result.code, message: result.message, details: result.details }
          end
        end
      end.new
    end

    def tool_description_for(op)
      parts = []
      desc = op.description
      parts << desc if desc
      parts << op.name unless desc

      guards = op.contract.guards
      if guards.any?
        messages = guards.map { |g| g[:message] || g[:name].to_s }
        parts << "Preconditions: #{messages.join("; ")}."
      end

      errors = op.contract.errors
      parts << "Errors: #{errors.join(", ")}." if errors.any?

      parts.join("\n")
    end

    def reject_unknown_options!(_klass, opts)
      return if opts.empty?

      raise ArgumentError, "#{opts.keys.first}: is not a valid option for Operation tools"
    end

    private_class_method :build_tool, :tool_description_for, :reject_unknown_options!
  end
end
