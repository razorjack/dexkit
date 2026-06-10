# frozen_string_literal: true

# Modules loaded before class body (no reference to Dex::Event needed)
require_relative "event/execution_state"
require_relative "event/metadata"
require_relative "event/suppression"
require_relative "event/mode_override"

module Dex
  class Event
    RESERVED_PROP_NAMES = %i[
      id timestamp trace_id caused_by_id caused_by event_ancestry
      context publish metadata
    ].to_set.freeze

    include PropsSetup
    include TypeCoercion
    include ContextSetup

    extend Registry

    class << self
      def to_h
        Export.build_hash(self)
      end

      def to_json_schema
        Export.build_json_schema(self)
      end

      def export(format: :hash)
        unless %i[hash json_schema].include?(format)
          raise ArgumentError, "unknown format: #{format.inspect}. Known: :hash, :json_schema"
        end

        sorted = registry.sort_by(&:name)
        sorted.map do |klass|
          case format
          when :hash then klass.to_h
          when :json_schema then klass.to_json_schema
          end
        end
      end
    end

    def self._warn(message)
      Dex.warn("Event: #{message}")
    end

    def self.validate_event_class!(klass)
      return if klass.is_a?(Class) && klass < Dex::Event

      raise ArgumentError, "#{klass.inspect} is not a Dex::Event subclass"
    end

    # Rebuild a frozen event instance from a serialized payload and metadata.
    #
    # Accepts the event class directly (MyEvent) or as a String ("MyEvent").
    # The String form is useful for generic consumers that receive the class
    # name on the wire. payload and metadata may use symbol or string keys
    # interchangeably.
    def self.reconstruct(event_class_or_name, payload, metadata_hash)
      event_class = _resolve_event_class(event_class_or_name)
      validate_event_class!(event_class)

      unless payload.is_a?(Hash)
        raise ArgumentError,
          "Dex::Event.reconstruct expects payload to be a Hash, got #{payload.inspect} (#{payload.class})"
      end
      unless metadata_hash.is_a?(Hash)
        raise ArgumentError,
          "Dex::Event.reconstruct expects metadata to be a Hash, got #{metadata_hash.inspect} (#{metadata_hash.class})"
      end

      _validate_payload_keys!(event_class, payload)
      coerced = event_class.send(:_coerce_serialized_hash, payload)
      _validate_coerced_payload!(event_class, payload, coerced)

      metadata = Metadata.new(
        id: _required_metadata(metadata_hash, :id),
        timestamp: _parse_timestamp(Dex::HashAccess.fetch(metadata_hash, :timestamp)),
        trace_id: _required_metadata(metadata_hash, :trace_id),
        caused_by_id: Dex::HashAccess.fetch(metadata_hash, :caused_by_id),
        event_ancestry: Dex::HashAccess.fetch(metadata_hash, :event_ancestry) || [],
        origin_service: Dex::HashAccess.fetch(metadata_hash, :origin_service)
      )

      _build_frozen_event(event_class, metadata) do |name|
        coerced[name]
      end
    end

    def self._resolve_event_class(ref)
      return ref if ref.is_a?(Class)

      begin
        Object.const_get(ref.to_s)
      rescue NameError
        raise ArgumentError, "Unknown event class #{ref.inspect}"
      end
    end

    def self._parse_timestamp(value)
      raise ArgumentError, "metadata must include :timestamp" if value.nil?
      return value if value.is_a?(Time)

      Time.parse(value.to_s)
    end

    def self._required_metadata(metadata_hash, key)
      value = Dex::HashAccess.fetch(metadata_hash, key)
      raise ArgumentError, "metadata must include :#{key}" if value.nil?

      value
    end

    # Reconstruct is the entry point for wire data (queue consumers,
    # replay tooling), so malformed payloads must fail loudly here rather
    # than surface later as a frozen event with nil or mistyped props.
    # _build_frozen_event bypasses the Literal initializer on purpose, so
    # the type checks new() would perform have to happen here.
    def self._validate_payload_keys!(event_class, payload)
      declared = event_class.literal_properties.map(&:name)
      declared_set = declared.to_set

      unknown = payload.each_key.reject do |key|
        (key.is_a?(Symbol) || key.is_a?(String)) && declared_set.include?(key.to_sym)
      end
      return if unknown.empty?

      raise ArgumentError,
        "Dex::Event.reconstruct payload for #{event_class.name || event_class} has unknown keys: " \
        "#{unknown.map(&:inspect).join(", ")}. Declared props: #{declared.map(&:inspect).join(", ")}."
    end

    def self._validate_coerced_payload!(event_class, payload, coerced)
      event_class.literal_properties.each do |prop|
        value = coerced[prop.name]
        next if prop.type === value

        class_name = event_class.name || event_class
        unless payload.key?(prop.name) || payload.key?(prop.name.to_s)
          raise ArgumentError,
            "Dex::Event.reconstruct payload for #{class_name} is missing required prop :#{prop.name}"
        end

        raise ArgumentError,
          "Dex::Event.reconstruct payload for #{class_name} has an invalid value for :#{prop.name}: " \
          "expected #{Dex::TypeSerializer.to_string(prop.type)}, got #{value.inspect} (#{value.class})"
      end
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

    # Rebuild a frozen event instance with a new metadata that carries
    # origin_service. Preserves all prop values. Internal helper for
    # dispatch_received, exposed so custom bus implementations can stamp
    # received events without re-inventing the ceremony.
    def self._with_origin(event, origin_service)
      # Skip the rebuild when nothing changes: no origin to stamp, or the
      # event already carries this exact origin. The nil case is defensive
      # (Bus.dispatch_external already short-circuits on nil origin), but
      # the guard keeps this method safe for external callers too.
      return event if origin_service.nil? || event.metadata.origin_service == origin_service

      new_metadata = event.metadata.with(origin_service: origin_service)
      _build_frozen_event(event.class, new_metadata) do |name|
        event.instance_variable_get(:"@#{name}")
      end
    end

    # Allocate a frozen event instance with the given metadata. The block
    # supplies the value for each declared prop name. Callers decide where
    # those values come from — a coerced payload hash (reconstruct) or an
    # existing event's instance variables (_with_origin).
    def self._build_frozen_event(event_class, metadata)
      instance = event_class.allocate
      event_class.literal_properties.each do |prop|
        instance.instance_variable_set(:"@#{prop.name}", yield(prop.name))
      end
      instance.instance_variable_set(:@metadata, metadata)
      instance.freeze
      instance
    end

    # --- Instance ---

    attr_reader :metadata

    def after_initialize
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

    def self.publish(caused_by: nil, **kwargs)
      if caused_by && !caused_by.is_a?(Dex::Event)
        raise ArgumentError,
          "#{name || self}.publish expects caused_by: to be a Dex::Event, " \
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
    # one run only. Use sparingly — this bypasses handler-author decisions
    # about retries and transactional coupling.
    def self.with_handler_mode(mode, &block)
      ModeOverride.with(mode, &block)
    end

    # Serialization
    def as_json
      {
        "type" => self.class.name,
        "payload" => _props_as_json,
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
