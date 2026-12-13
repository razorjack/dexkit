# frozen_string_literal: true

require "active_support/core_ext/string/inflections"

module Dex
  # The trusted fiber-local identity stack: on whose authority are we
  # acting *now*. Each entry pairs the live principal (a user, an API key,
  # a hash actor) with its canonical deep-frozen descriptor.
  #
  # Identity is deliberately separate from Dex::Trace. Traces record what
  # happened (history, restorable from untrusted payloads); the identity
  # stack says who is acting (authority, installed only through
  # Dex.with_actor). Trace.restore never touches this stack — history
  # never becomes authority.
  module Identity
    FIBER_KEY = :_dex_identity

    Entry = Data.define(:principal, :descriptor)

    class << self
      def with(principal, extra)
        if principal.nil?
          raise ArgumentError,
            "Dex.with_actor requires a principal (a user, an API key, an actor hash, ...), got nil. " \
            "To run without authority, don't wrap the block in with_actor at all."
        end

        descriptor = canonicalize(principal, extra)
        entry = Entry.new(
          principal: principal.is_a?(Hash) ? descriptor : principal,
          descriptor: descriptor
        )

        pushed = mirrored = false
        stack.push(entry)
        pushed = true
        if Dex::Trace.active?
          Dex::Trace.push(Trace::Frame::Actor.from_descriptor(descriptor))
          mirrored = true
        end
        yield
      ensure
        Dex::Trace.pop if mirrored
        stack.pop if pushed
      end

      # The innermost entry — current authority. Nil without an installed
      # identity.
      def current
        stack.last
      end

      def principal
        current&.principal
      end

      def descriptor
        current&.descriptor
      end

      # Actor frames mirroring the whole stack, oldest first. Used to seed
      # trace history when a trace starts under an installed identity.
      def actor_frames
        stack.map { |entry| Trace::Frame::Actor.from_descriptor(entry.descriptor) }
      end

      # The versioned identity envelope attached to async payloads: reduced
      # identity only ({type, id} — lookup data, never claims), and only
      # when the app has configured the codec (principal_loader) that can
      # resolve it on the other side. No loader, no envelope.
      def envelope
        return nil unless Dex.configuration.principal_loader

        descriptor = current&.descriptor
        return nil unless descriptor

        reduced = { type: descriptor[:type] }
        reduced[:id] = descriptor[:id] if descriptor[:id]
        { v: 1, descriptor: reduced }
      end

      # The worker-side envelope for operation and event handler jobs:
      # restore trace history first, then reinstall identity through
      # with_restored, so the restored actor frame nests inside the
      # history and a denial during restore carries the original trace.
      def restore_worker(trace:, identity:, operation:, &block)
        Dex::Trace.restore(trace) { with_restored(identity, operation: operation, &block) }
      end

      # The trusted async restore boundary. Every envelope is resolved
      # through the app's principal_loader — queued claims never become
      # authority directly. A nil loader result or a re-derived-descriptor
      # mismatch is a denial; a loader exception propagates raw (an
      # infrastructure failure, retryable — revocation and outages are
      # different events). Installs fresh authority (new actor frame);
      # restored trace frames remain history.
      def with_restored(envelope, operation:, &block)
        return yield if envelope.nil?

        claimed = envelope_descriptor(envelope)
        loader = Dex.configuration.principal_loader
        unless loader
          raise Dex::NotAuthorized.new(
            operation: operation, actor_descriptor: claimed,
            message: "#{operation} carried an identity envelope but no principal_loader is " \
              "configured — identity cannot be restored, failing closed."
          )
        end

        principal = loader.call(claimed)
        if principal.nil?
          raise Dex::NotAuthorized.new(operation: operation, actor_descriptor: claimed)
        end

        derived = canonicalize(principal, {})
        unless derived[:type] == claimed[:type] && derived[:id].to_s == claimed[:id].to_s
          raise Dex::NotAuthorized.new(
            operation: operation, actor_descriptor: claimed,
            message: "#{operation} identity restore mismatch: the loaded principal does not " \
              "match the queued descriptor."
          )
        end

        with(principal, {}, &block)
      end

      def envelope_descriptor(envelope)
        descriptor = Dex::HashAccess.fetch(envelope, :descriptor) || {}
        reduced = { type: Dex::HashAccess.fetch(descriptor, :type)&.to_s }
        id = Dex::HashAccess.fetch(descriptor, :id)
        reduced[:id] = id.to_s unless id.nil?
        reduced
      end

      # Derive the canonical descriptor for a principal: symbol-keyed,
      # String :type/:id, JSON-safe values only, recursively frozen.
      def canonicalize(principal, extra = {})
        descriptor =
          if principal.is_a?(Hash)
            canonicalize_hash(principal, source: "actor hash")
          elsif principal.respond_to?(:to_dex_actor)
            canonicalize_hash(principal.to_dex_actor,
              source: "#{principal.class.name || principal.class.inspect}#to_dex_actor")
          else
            derive_descriptor(principal)
          end

        descriptor = merge_extra(descriptor, extra) unless extra.empty?
        Dex::Deep.frozen_copy(descriptor)
      end

      private

      def stack
        Fiber[FIBER_KEY] ||= []
      end

      def canonicalize_hash(hash, source:)
        unless hash.is_a?(Hash)
          raise ArgumentError,
            "#{source} must be a Hash descriptor with at least :type, got #{hash.class}."
        end

        normalized = strict_normalize(hash, source: source)
        type = normalized.delete("type")
        if type.nil? || !type.is_a?(String) || type.strip.empty?
          raise ArgumentError,
            "#{source} must include a non-blank :type (String or Symbol), got #{type.inspect}."
        end

        descriptor = { type: type }
        if normalized.key?("id")
          descriptor[:id] = canonical_id(normalized.delete("id"), source: source)
        end
        normalized.each { |key, value| descriptor[key.to_sym] = value }
        descriptor
      end

      def derive_descriptor(principal)
        class_name = principal.class.name
        if class_name.nil?
          raise ArgumentError,
            "Cannot derive an actor descriptor for an instance of an anonymous class " \
            "(#{principal.class.inspect}). Implement #to_dex_actor returning at least { type: }."
        end
        unless principal.respond_to?(:id)
          raise ArgumentError,
            "Cannot derive an actor descriptor for #{class_name}: it does not respond to #id. " \
            "Implement #to_dex_actor returning at least { type: }."
        end

        {
          type: class_name.underscore,
          id: canonical_id(principal.id, source: "#{class_name}#id")
        }
      end

      def canonical_id(id, source:)
        unless id.is_a?(String) || id.is_a?(Symbol) || id.is_a?(Integer)
          raise ArgumentError,
            "#{source} must yield a String, Symbol, or Integer id, got #{id.inspect} (#{id.class}). " \
            "Implement #to_dex_actor to provide a serializable id."
        end

        value = id.to_s
        if value.strip.empty?
          raise ArgumentError,
            "#{source} must yield a non-blank id, got #{id.inspect}. " \
            "Implement #to_dex_actor to provide a usable id."
        end

        value
      end

      # Collision check runs on the *normalized* keys: Ruby keyword splats
      # accept String keys (`**{"type" => ...}`), which would slip past a
      # Symbol-only check and let extra metadata forge the derived
      # identity. Strict normalization stringifies both forms first.
      def merge_extra(descriptor, extra)
        normalized = strict_normalize(extra, source: "Dex.with_actor extra metadata")

        collisions = normalized.keys & %w[type id]
        unless collisions.empty?
          raise ArgumentError,
            "Dex.with_actor extra metadata cannot override " \
            "#{collisions.map { |key| ":#{key}" }.join(", ")} — " \
            "they are derived from the principal itself."
        end

        normalized.each { |key, value| descriptor[key.to_sym] = value }
        descriptor
      end

      def strict_normalize(hash, source:)
        Dex::Wire::Strict.call(hash)
      rescue Dex::Wire::UnsafeValue => e
        raise ArgumentError,
          "#{source} contains values that are not JSON-safe: #{e.message}"
      end
    end
  end
end
