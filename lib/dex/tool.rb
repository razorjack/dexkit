# frozen_string_literal: true

require_relative "tool/operation_builder"
require_relative "tool/query_builder"
require_relative "tool/explain_builder"

module Dex
  module Tool
    QUERY_TOOL_OPTIONS = %i[scope serialize limit only_filters except_filters only_sorts].freeze

    module_function

    def from(klass, **opts)
      require_ruby_llm!

      if klass < Dex::Query
        validate_query_tool_options!(klass, opts)
        build_query_tool(klass, **opts)
      elsif klass < Dex::Operation
        reject_unknown_options!(klass, opts)
        build_tool(klass)
      else
        raise ArgumentError, "expected a Dex::Operation or Dex::Query subclass, got #{klass}"
      end
    end

    def all
      require_ruby_llm!
      Operation.registry.sort_by(&:name).map { |klass| build_tool(klass) }
    end

    def from_namespace(namespace)
      require_ruby_llm!
      prefix = "#{namespace}::"
      Operation.registry
        .select { |op| op.name&.start_with?(prefix) }
        .sort_by(&:name)
        .map { |klass| build_tool(klass) }
    end

    def explain_tool
      require_ruby_llm!
      build_explain_tool
    end

    def require_ruby_llm!
      require "ruby_llm"
    rescue LoadError
      raise LoadError,
        "Dex::Tool requires the ruby-llm gem. Add `gem 'ruby_llm'` to your Gemfile."
    end

    private_class_method :require_ruby_llm!
  end
end
