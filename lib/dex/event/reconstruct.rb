# frozen_string_literal: true

module Dex
  class Event
    # Class-level machinery for rebuilding frozen events from serialized
    # payloads: Event.reconstruct plus the origin-stamping and allocation
    # helpers shared with Bus.dispatch_external. Extended onto Dex::Event.
    module Reconstruct
      # Rebuild a frozen event instance from a serialized payload and metadata.
      #
      # Accepts the event class directly (MyEvent) or as a String ("MyEvent").
      # The String form is useful for generic consumers that receive the class
      # name on the wire. payload and metadata may use symbol or string keys
      # interchangeably.
      def reconstruct(event_class_or_name, payload, metadata_hash)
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

      # Rebuild a frozen event instance with a new metadata that carries
      # origin_service. Preserves all prop values. Internal helper for
      # dispatch_received, exposed so custom bus implementations can stamp
      # received events without re-inventing the ceremony.
      def _with_origin(event, origin_service)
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

      def _resolve_event_class(ref)
        return ref if ref.is_a?(Class)

        begin
          Object.const_get(ref.to_s)
        rescue NameError
          raise ArgumentError, "Unknown event class #{ref.inspect}"
        end
      end

      def _parse_timestamp(value)
        raise ArgumentError, "metadata must include :timestamp" if value.nil?
        return value if value.is_a?(Time)

        Time.parse(value.to_s)
      end

      def _required_metadata(metadata_hash, key)
        value = Dex::HashAccess.fetch(metadata_hash, key)
        raise ArgumentError, "metadata must include :#{key}" if value.nil?

        value
      end

      # Reconstruct is the entry point for wire data (queue consumers,
      # replay tooling), so malformed payloads must fail loudly here rather
      # than surface later as a frozen event with nil or mistyped props.
      # _build_frozen_event bypasses the Literal initializer on purpose, so
      # the type checks new() would perform have to happen here.
      def _validate_payload_keys!(event_class, payload)
        declared = event_class.literal_properties.map(&:name)
        declared_set = declared.to_set

        unknown = payload.each_key.reject do |key|
          (key.is_a?(Symbol) || key.is_a?(String)) && declared_set.include?(key.to_sym)
        end
        unless unknown.empty?
          raise ArgumentError,
            "Dex::Event.reconstruct payload for #{Dex.label(event_class)} has unknown keys: " \
            "#{unknown.map(&:inspect).join(", ")}. Declared props: #{declared.map(&:inspect).join(", ")}."
        end

        duplicated = declared.select { |name| payload.key?(name) && payload.key?(name.to_s) }
        return if duplicated.empty?

        raise ArgumentError,
          "Dex::Event.reconstruct payload for #{Dex.label(event_class)} has both a String and a Symbol " \
          "key for #{duplicated.map(&:inspect).join(", ")}. Pass each prop under one key."
      end

      def _validate_coerced_payload!(event_class, payload, coerced)
        event_class.literal_properties.each do |prop|
          value = coerced[prop.name]
          next if prop.type === value

          class_name = Dex.label(event_class)
          unless payload.key?(prop.name) || payload.key?(prop.name.to_s)
            raise ArgumentError,
              "Dex::Event.reconstruct payload for #{class_name} is missing required prop :#{prop.name}"
          end

          raise ArgumentError,
            "Dex::Event.reconstruct payload for #{class_name} has an invalid value for :#{prop.name}: " \
            "expected #{Dex::TypeSerializer.to_string(prop.type)}, got #{value.inspect} (#{value.class})"
        end
      end

      # Allocate a frozen event instance with the given metadata. The block
      # supplies the value for each declared prop name. Callers decide where
      # those values come from - a coerced payload hash (reconstruct) or an
      # existing event's instance variables (_with_origin).
      def _build_frozen_event(event_class, metadata)
        instance = event_class.allocate
        event_class.literal_properties.each do |prop|
          instance.instance_variable_set(:"@#{prop.name}", Dex::Deep.frozen_copy(yield(prop.name)))
        end
        instance.instance_variable_set(:@metadata, metadata)
        instance.freeze
        instance
      end
    end
  end
end
