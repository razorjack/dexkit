# frozen_string_literal: true

module Dex
  # The RubyLLM renderer over Dex::Kiosk. Tools are thin: rendering
  # reflects the current principal's visible set, and execute delegates
  # entirely through Kiosk.call under the principal ambient at
  # execution time — nothing is captured at render time.
  #
  # Concurrency contract: identity is fiber-local. RubyLLM's default
  # sequential tool execution runs inside the caller's Dex.with_actor and
  # works. Concurrent tool execution (threads/fibers) does NOT inherit
  # fiber-locals — each concurrent execution context must install
  # Dex.with_actor (and any Dex.with_context) explicitly, or calls fail
  # closed as unauthenticated.
  module Tool
    module_function

    # Renders the kiosk's visible items — including the explain item —
    # as RubyLLM tools. Because the rendered set reflects *this* actor's
    # visibility, re-render when switching actors; execute re-checks
    # visibility and authorization regardless.
    def for(kiosk)
      require_ruby_llm!
      unless kiosk.is_a?(Class) && kiosk < Dex::Kiosk
        raise ArgumentError, "Dex::Tool.for expects a Dex::Kiosk subclass, got #{kiosk.inspect}"
      end

      kiosk.manifest["items"].map { |entry| build_tool(kiosk, entry) }
    end

    # Builds a single-item anonymous, unregistered kiosk around one
    # operation or query and renders it. Takes the full item projection —
    # visible:, params:, serialize:, errors:, ... — and cannot express an
    # item Kiosk validation would reject. Returns nil when the item is not
    # visible to the current principal: like Tool.for, it renders from the
    # actor-specific manifest, so a hidden item's name, description, and
    # schema are never rendered.
    def from(klass, **options)
      require_ruby_llm!

      kiosk = Class.new(Dex::Kiosk)
      if klass.is_a?(Class) && klass < Dex::Query
        kiosk.query(klass, **options)
      elsif klass.is_a?(Class) && klass < Dex::Operation
        kiosk.operation(klass, **options)
      else
        raise ArgumentError,
          "Dex::Tool.from expects a Dex::Operation or Dex::Query subclass, got #{klass.inspect}"
      end

      entry = kiosk.manifest["items"].first
      entry && build_tool(kiosk, entry)
    end

    def build_tool(kiosk, entry)
      item_name = entry["name"]
      tool_description = describe(entry)
      schema = entry["params"]

      Class.new(RubyLLM::Tool) do
        define_method(:name) { item_name }
        define_method(:description) { tool_description }
        define_method(:params_schema) { schema }

        define_method(:execute) do |**params|
          result = kiosk.call(item_name, params: params)
          case result
          when Dex::Ok
            result.value
          when Dex::Err
            { "error" => result.code.to_s, "message" => result.message,
              "details" => result.details }.compact
          end
        end
      end.new
    end

    def describe(entry)
      parts = []
      parts << entry["description"] if entry["description"]
      errors = entry["errors"] || []
      unless errors.empty?
        parts << "Errors: #{errors.map { |e| "#{e["code"]} (#{e["message"]})" }.join(", ")}."
      end
      parts << entry["name"] if parts.empty?
      parts.join("\n")
    end

    def require_ruby_llm!
      require "ruby_llm"
    rescue LoadError
      raise LoadError,
        "Dex::Tool requires the ruby-llm gem. Add `gem 'ruby_llm'` to your Gemfile."
    end

    private_class_method :require_ruby_llm!, :build_tool, :describe
  end
end
