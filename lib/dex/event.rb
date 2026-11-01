# frozen_string_literal: true

# Modules loaded before class body (no reference to Dex::Event needed)
require_relative "event/metadata"
require_relative "event/suppression"
require_relative "event/mode_override"
require_relative "event/reconstruct"

module Dex
  class Event
    RESERVED_PROP_NAMES = %i[
      id timestamp trace_id caused_by_id caused_by event_ancestry
      context publish metadata as_json props_to_h
    ].to_set.freeze

    include PropsSetup
    include TypeCoercion
    include ContextSetup

    extend Registry
    extend Registry::Export
    extend Description
    extend Reconstruct

    def self.to_h
      Export.build_hash(self)
    end

    def self.to_json_schema
      Export.build_json_schema(self)
    end

    def self.validate_event_class!(klass)
      return if klass.is_a?(Class) && klass < Dex::Event

      raise ArgumentError, "#{klass.inspect} is not a Dex::Event subclass"
    end

    # Run handlers for an event WITHOUT triggering publish-side effects
    # (persistence, :event_published instrumentation). Used by custom
    # message-queue consumers and replay tooling to dispatch an event
    # that originated outside this process.
    #
    # Returns the dispatched event (the clone carrying origin_service when
    # origin: is given), or nil when the event class is suppressed.
    #
    # The event argument is validated at the boundary: a deserialization
    # bug in a queue consumer that yields the wrong object must fail
    # loudly here, not silently no-op because no handlers match.
    def self.dispatch_received(event, origin: nil)
      unless event.is_a?(Dex::Event)
        raise ArgumentError,
          "Dex::Event.dispatch_received expects a Dex::Event instance, got #{event.class}"
      end
      if !origin.nil? && !(origin.is_a?(String) && !origin.empty?)
        raise ArgumentError,
          "Dex::Event.dispatch_received expects origin: to be a non-empty String or nil, " \
          "got #{origin.inspect} (#{origin.class})"
      end

      Bus.dispatch_external(event, origin: origin)
    end

    def self.publish(caused_by: nil, **kwargs)
      if caused_by && !caused_by.is_a?(Dex::Event)
        raise ArgumentError,
          "#{Dex.label(self)}.publish expects caused_by: to be a Dex::Event, " \
          "got #{caused_by.inspect} (#{caused_by.class})"
      end

      if caused_by
        Dex::Trace.with_event_context(caused_by) do
          new(**kwargs).publish
        end
      else
        new(**kwargs).publish
      end
    end

    # Suppression
    def self.suppress(*classes, &block)
      Suppression.suppress(*classes, &block)
    end

    # Block-scoped override for handler execution mode. All handlers dispatched
    # for events published inside the block run in the given mode, ignoring
    # their declared mode. Intended for bulk operations (backfills, data
    # migrations) where the operator wants a uniform dispatch strategy for
    # one run only. Use sparingly - this bypasses handler-author decisions
    # about retries and transactional coupling.
    def self.with_handler_mode(mode, &block)
      ModeOverride.with(mode, &block)
    end

    # --- Instance ---

    attr_reader :metadata

    # Prop values are replaced with frozen copies of their Hash/Array/String
    # structure, so neither the publisher's objects nor a handler can change
    # a published event (async handlers serialize it later, after commit).
    def after_initialize
      self.class.literal_properties.each do |prop|
        ivar = :"@#{prop.name}"
        instance_variable_set(ivar, Dex::Deep.frozen_copy(instance_variable_get(ivar)))
      end
      @metadata = Metadata.build
      freeze
    end

    # Metadata delegates
    def id = metadata.id
    def timestamp = metadata.timestamp
    def trace_id = metadata.trace_id
    def caused_by_id = metadata.caused_by_id
    def event_ancestry = metadata.event_ancestry

    # Publishing. Returns the event so callers can keep it for caused_by:
    # chaining or id capture.
    def publish
      Bus.publish(self)
      self
    end

    # Serialization
    def as_json
      {
        "type" => self.class.name,
        "payload" => props_to_h,
        "metadata" => metadata.as_json
      }
    end
  end
end

# Classes loaded after Event is defined (they reference Dex::Event)
require_relative "event/bus"
require_relative "event/handler"
require_relative "event/processor"
require_relative "event/export"
