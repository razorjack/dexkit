# frozen_string_literal: true

require_relative "version"

module Dex
  module Guides
    ROOT = File.expand_path("../../guides/llm", __dir__)

    Guide = Data.define(:file, :covers, :topics) do
      def path = File.join(ROOT, file)

      def lines = File.foreach(path).count

      def kilobytes = (File.size(path) / 1024.0).round
    end

    ALL = [
      Guide.new(
        file: "OPERATION.md",
        covers: "Dex::Operation",
        topics: "props, contracts, guards, authorization, results and errors, callbacks, " \
          "transactions, async, tracing, testing"
      ),
      Guide.new(
        file: "FUNC.md",
        covers: "Dex::Func",
        topics: "typed computations with props, errors and results, testing"
      ),
      Guide.new(
        file: "EVENT.md",
        covers: "Dex::Event and Dex::Event::Handler",
        topics: "defining, publishing, handling, tracing, suppression, persistence, testing"
      ),
      Guide.new(
        file: "FORM.md",
        covers: "Dex::Form",
        topics: "fields, normalization, validation, nested forms, record binding, Rails integration, testing"
      ),
      Guide.new(
        file: "QUERY.md",
        covers: "Dex::Query",
        topics: "filters, sorting, from_params, from_serialized, form binding, testing"
      ),
      Guide.new(
        file: "WEBHOOK.md",
        covers: "Dex::Webhook",
        topics: "provider envelope, verification, typed extraction, dedup, async, receiving, testing"
      ),
      Guide.new(
        file: "TOOL.md",
        covers: "Dex::Kiosk and Dex::Tool",
        topics: "operation and query items, interceptors, explain, manifest, RubyLLM tools"
      ),
      Guide.new(
        file: "PRIMITIVES.md",
        covers: "Integration primitives",
        topics: "Dex::Wire, Dex::Input, Dex::Instrumentation, identity, authorization, " \
          "serialized calls, event reconstruction"
      )
    ].freeze

    def self.index
      entries = ALL.map do |guide|
        [
          "#{guide.file} (#{guide.lines} lines, #{guide.kilobytes} KB)",
          "  #{guide.covers}: #{guide.topics}",
          "  #{guide.path}"
        ].join("\n")
      end

      [
        "dexkit #{Dex::VERSION} guides for coding agents",
        "Read a pattern's guide before you write, call or test code that uses it.",
        *entries
      ].join("\n\n") + "\n"
    end
  end
end
