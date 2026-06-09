# frozen_string_literal: true

require "literal"
require "time"

require_relative "dex/version"
require_relative "dex/support/concern"
require_relative "dex/support/hash_access"
require_relative "dex/support/ref_type"
require_relative "dex/support/type_coercion"
require_relative "dex/support/props_setup"
require_relative "dex/support/context_dsl"
require_relative "dex/support/context_setup"
require_relative "dex/error"
require_relative "dex/operation_failed"
require_relative "dex/timeout"
require_relative "dex/halt"
require_relative "dex/halt_interceptor"
require_relative "dex/instrumentation"
require_relative "dex/support/settings"
require_relative "dex/support/pipeline"
require_relative "dex/layer"
require_relative "dex/execution"
require_relative "dex/support/executable"
require_relative "dex/support/registry"
require_relative "dex/support/type_serializer"
require_relative "dex/support/props_export"
require_relative "dex/support/contract_export"
require_relative "dex/id"
require_relative "dex/trace"
require_relative "dex/ok"
require_relative "dex/err"
require_relative "dex/match"
require_relative "dex/operation"
require_relative "dex/func"
require_relative "dex/wire"
require_relative "dex/event"
require_relative "dex/tool"
require_relative "dex/form"
require_relative "dex/query"

module Dex
  class Configuration
    VALID_EVENT_HANDLER_MODES = %i[inline async].freeze

    attr_accessor :event_store
    attr_reader :transaction_adapter, :ticket_class, :event_handler_mode, :service_name

    def initialize
      @ticket_class = nil
      @transaction_adapter = nil
      @event_store = nil
      @event_handler_mode = :inline
      @service_name = nil
    end

    def service_name=(value)
      if value.nil?
        @service_name = nil
      elsif value.is_a?(String) && !value.strip.empty?
        @service_name = value
      else
        raise ArgumentError,
          "service_name must be a non-blank String or nil, got #{value.inspect}"
      end
    end

    def event_handler_mode=(mode)
      unless VALID_EVENT_HANDLER_MODES.include?(mode)
        raise ArgumentError,
          "event_handler_mode must be one of #{VALID_EVENT_HANDLER_MODES.inspect}, got #{mode.inspect}"
      end

      if mode == :async && !defined?(ActiveJob::Base)
        raise LoadError,
          "Cannot set event_handler_mode to :async because ActiveJob is not loaded. " \
          "Add 'activejob' to your Gemfile, or use :inline."
      end

      @event_handler_mode = mode
    end

    def ticket_class=(klass)
      if klass
        unless klass.respond_to?(:create!) && klass.respond_to?(:find)
          missing = []
          missing << "create!" unless klass.respond_to?(:create!)
          missing << "find" unless klass.respond_to?(:find)
          raise ArgumentError,
            "ticket_class #{klass} must respond to create! and find. " \
            "Missing: #{missing.join(", ")}. " \
            "See the async documentation for the required ticket model protocol."
        end
      end
      @ticket_class = klass
      Operation::AsyncProxy.remove_instance_variable(:@_ticket_class_validated) \
        if defined?(Operation::AsyncProxy) &&
          Operation::AsyncProxy.instance_variable_defined?(:@_ticket_class_validated)
    end

    def transaction_adapter=(adapter)
      @transaction_adapter = Operation::TransactionAdapter.normalize_name(adapter)
    end
  end

  class << self
    def warn(message)
      if defined?(Rails) && Rails.respond_to?(:logger) && Rails.logger
        Rails.logger.warn("[Dex] #{message}")
      else
        Kernel.warn("[Dex] #{message}")
      end
    end

    def configuration
      @configuration ||= Configuration.new
    end

    def configure
      yield(configuration)
    end

    def ticket_class
      configuration.ticket_class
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
