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
require_relative "dex/invalid_input"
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
require_relative "dex/identity"
require_relative "dex/input"
require_relative "dex/not_authorized"
require_relative "dex/authorize"
require_relative "dex/annotate"
require_relative "dex/ok"
require_relative "dex/err"
require_relative "dex/match"
require_relative "dex/operation"
require_relative "dex/func"
require_relative "dex/wire"
require_relative "dex/event"
require_relative "dex/kiosk"
require_relative "dex/tool"
require_relative "dex/form"
require_relative "dex/query"

module Dex
  class Configuration
    attr_accessor :event_store
    attr_reader :transaction_adapter, :ticket_class, :event_handler_mode, :service_name,
      :authorize_with, :authorization_context, :principal_loader

    def initialize
      @ticket_class = nil
      @transaction_adapter = nil
      @event_store = nil
      @event_handler_mode = :inline
      @service_name = nil
      @authorize_with = nil
      @authorization_context = nil
      @principal_loader = nil
    end

    # The global authorization bridge — an object implementing
    # allowed?(check) and optionally scope(request). Overridable per
    # hierarchy via the authorize_with class DSL.
    def authorize_with=(bridge)
      @authorize_with = bridge.nil? ? nil : Authorize.validate_bridge!(bridge, "config.authorize_with")
    end

    # A callable returning extra policy context (a Hash), snapshotted once
    # per evaluation and passed to every check.
    def authorization_context=(provider)
      if !provider.nil? && !provider.respond_to?(:call)
        raise ArgumentError,
          "authorization_context must be a callable returning a Hash, got #{provider.inspect}."
      end
      @authorization_context = provider
    end

    # The identity codec for async transport: a callable taking a reduced
    # descriptor ({type:, id:}) and returning the live principal (or nil
    # to deny). Configuring it enables the identity envelope on enqueued
    # operations and events.
    def principal_loader=(loader)
      if !loader.nil? && !loader.respond_to?(:call)
        raise ArgumentError,
          "principal_loader must be a callable taking a descriptor Hash, got #{loader.inspect}."
      end
      @principal_loader = loader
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
      Event::Handler.validate_mode!(mode, subject: "event_handler_mode")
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

    # Install an identity for the duration of the block. The principal is
    # the live object (a user, an API key, a hash actor); its canonical
    # descriptor is derived once, validated JSON-safe, and deep-frozen.
    # Nesting pushes; the innermost entry is the current authority.
    def with_actor(principal, **extra, &block)
      Identity.with(principal, extra, &block)
    end

    # The live principal installed by the innermost with_actor, or nil.
    def principal
      Identity.principal
    end

    # The canonical frozen descriptor of the innermost identity, or nil.
    def actor
      Identity.descriptor
    end

    def system(name = nil)
      return { type: "system" }.freeze if name.nil?

      id = name.to_s
      if id.strip.empty?
        raise ArgumentError, "Dex.system requires a non-blank name, got #{name.inspect}."
      end

      { type: "system", id: id }.freeze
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
