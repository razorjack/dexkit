# frozen_string_literal: true

module Dex
  module Trace
    module Frame
      TYPES = %i[actor operation handler external].freeze

      def self.build(hash)
        hash = symbolize_keys(hash)
        type = hash[:type]&.to_sym
        raise ArgumentError, "trace frame type is required" unless type

        case type
        when :actor then Actor.build(hash)
        when :operation then Operation.build(hash)
        when :handler then Handler.build(hash)
        when :external then External.build(hash)
        else raise ArgumentError, "unknown trace frame type: #{type.inspect}"
        end
      end

      def self.symbolize_keys(hash)
        hash.each_with_object({}) { |(k, v), h| h[k.respond_to?(:to_sym) ? k.to_sym : k] = v }
      end

      def self.display_id(id)
        return nil unless id

        prefix, suffix = id.split("_", 2)
        return id[0, 10] unless suffix

        "#{prefix}_#{suffix[0, 7]}"
      end

      class Actor < Data.define(:actor_type, :id, :extra)
        def type = :actor

        def self.from_user_hash(hash)
          hash = Frame.symbolize_keys(hash)
          actor_type = hash[:type]
          raise ArgumentError, "actor must include :type" if actor_type.nil? || actor_type.to_s.strip.empty?

          extra = hash.except(:type, :id)

          new(
            actor_type: actor_type.to_s,
            id: (hash.key?(:id) && !hash[:id].nil?) ? hash[:id].to_s : nil,
            extra: extra.empty? ? nil : extra.freeze
          )
        end

        def self.build(hash)
          extra = hash.except(:type, :actor_type, :id)

          new(
            actor_type: hash[:actor_type]&.to_s,
            id: (hash.key?(:id) && !hash[:id].nil?) ? hash[:id].to_s : nil,
            extra: extra.empty? ? nil : extra.freeze
          )
        end

        def to_h
          h = { type: :actor, actor_type: actor_type }
          h[:id] = id if id
          extra&.each { |k, v| h[k] = v }
          h
        end

        def to_s
          return "" unless actor_type

          id ? "#{actor_type}:#{id}" : actor_type.to_s
        end
      end

      class Operation < Data.define(:id, :class_name)
        def type = :operation

        def self.build(hash)
          new(
            id: (hash.key?(:id) && !hash[:id].nil?) ? hash[:id].to_s : nil,
            class_name: hash[:class]&.to_s
          )
        end

        def to_h
          h = { type: :operation }
          h[:id] = id if id
          h[:class] = class_name if class_name
          h
        end

        def to_s
          name = class_name || "Operation"
          display = Frame.display_id(id)
          display ? "#{name}(#{display})" : name
        end
      end

      class Handler < Data.define(:id, :class_name, :event_class, :event_id, :event_ancestry)
        def type = :handler

        def self.build(hash)
          new(
            id: (hash.key?(:id) && !hash[:id].nil?) ? hash[:id].to_s : nil,
            class_name: hash[:class]&.to_s,
            event_class: hash[:event_class]&.to_s,
            event_id: (hash.key?(:event_id) && !hash[:event_id].nil?) ? hash[:event_id].to_s : nil,
            event_ancestry: hash.key?(:event_ancestry) ? Array(hash[:event_ancestry]).compact.map(&:to_s) : nil
          )
        end

        def to_h
          h = { type: :handler }
          h[:id] = id if id
          h[:class] = class_name if class_name
          h[:event_class] = event_class if event_class
          h[:event_id] = event_id if event_id
          h[:event_ancestry] = event_ancestry if event_ancestry
          h
        end

        def to_s
          ec = event_class || "Event"
          hn = class_name || "Handler"
          display = Frame.display_id(id)
          display ? "[#{ec}] #{hn}(#{display})" : "[#{ec}] #{hn}"
        end
      end

      # Boundary frame for "we crossed an opaque external edge." Use for
      # webhook entry points, scheduled job batches, third-party API
      # invocations; anything whose inside the current process does not
      # own. `kind` and `target` are user-assigned strings.
      class External < Data.define(:id, :kind, :target, :duration_ms)
        def type = :external

        def self.build(hash)
          new(
            id: (hash.key?(:id) && !hash[:id].nil?) ? hash[:id].to_s : nil,
            kind: hash[:kind]&.to_s,
            target: hash[:target]&.to_s,
            duration_ms: hash[:duration_ms]
          )
        end

        def to_h
          h = { type: :external }
          h[:id] = id if id
          h[:kind] = kind if kind
          h[:target] = target if target
          h[:duration_ms] = duration_ms if duration_ms
          h
        end

        # id is deliberately omitted from the trace-string form — external
        # frames typically describe an opaque edge whose id is a local
        # correlation token, noisy in a human-readable trace line. The id
        # is still present on the frame and visible via to_h / .id.
        def to_s
          duration = duration_ms ? "#{duration_ms}ms" : nil
          inside = [kind, duration].compact.join(", ")
          inside = nil if inside.empty?

          if target && inside
            "#{target} [#{inside}]"
          elsif target
            target
          elsif kind
            "[#{inside}]"
          elsif inside
            "external [#{inside}]"
          else
            "external"
          end
        end
      end
    end
  end
end
