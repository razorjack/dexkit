# frozen_string_literal: true

require "zeitwerk"

require "literal"
require "time"

require_relative "dex/version"
require_relative "dex/support/concern"
require_relative "dex/support/ref_type"
require_relative "dex/support/type_coercion"
require_relative "dex/support/props_setup"
require_relative "dex/support/context_dsl"
require_relative "dex/support/context_setup"
require_relative "dex/error"
require_relative "dex/operation_failed"
require_relative "dex/timeout"
require_relative "dex/support/settings"
require_relative "dex/support/pipeline"
require_relative "dex/layer"
require_relative "dex/execution"
require_relative "dex/support/executable"
require_relative "dex/support/registry"
require_relative "dex/support/type_serializer"
require_relative "dex/support/props_export"
require_relative "dex/id"
require_relative "dex/trace"
require_relative "dex/operation"
require_relative "dex/event"
require_relative "dex/tool"
require_relative "dex/form"
require_relative "dex/query"

module Dex
  class Configuration
    attr_accessor :record_class, :event_store
    attr_reader :transaction_adapter

    def initialize
      @record_class = nil
      @transaction_adapter = nil
      @event_store = nil
    end

    def transaction_adapter=(adapter)
      @transaction_adapter = Operation::TransactionAdapter.normalize_name(adapter)
    end
  end

  class << self
    def warn(message)
      return unless defined?(Rails) && Rails.respond_to?(:logger) && Rails.logger

      Rails.logger.warn("[Dex] #{message}")
    end

    def configuration
      @configuration ||= Configuration.new
    end

    def configure
      yield(configuration)
    end

    def record_class
      configuration.record_class
    end

    def record_backend
      return @record_backend if defined?(@record_backend)
      @record_backend = Operation::RecordBackend.for(record_class)
    end

    def reset_record_backend!
      remove_instance_variable(:@record_backend) if defined?(@record_backend)
    end

    def transaction_adapter
      configuration.transaction_adapter
    end

    def transaction_adapter=(adapter)
      configuration.transaction_adapter = adapter
    end

    def actor
      frame = Dex::Trace.actor
      return nil unless frame

      payload = { type: frame.actor_type }
      payload[:id] = frame.id if frame.id
      payload.merge!(frame.extra) if frame.extra
      payload
    end

    def system(name = nil)
      h = { type: :system }
      h[:name] = name.to_s if name
      h.freeze
    end

    CONTEXT_KEY = :_dex_context
    EMPTY_CONTEXT = {}.freeze

    def context
      Fiber[CONTEXT_KEY] || EMPTY_CONTEXT
    end

    def with_context(**values)
      previous = Fiber[CONTEXT_KEY]
      Fiber[CONTEXT_KEY] = (previous || {}).merge(values)
      yield
    ensure
      Fiber[CONTEXT_KEY] = previous
    end
  end
end

require_relative "dex/railtie" if defined?(Rails::Railtie)
