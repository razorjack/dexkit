# frozen_string_literal: true

module Dex
  class Webhook
    # Routing tables for dispatcher classes, built lazily from the full
    # webhook registry and validated as a set: duplicate on values,
    # classes under a dispatcher that declare neither on nor abstract,
    # dispatchers shadowed by on-declaring descendants, and async custom
    # actors without a principal_loader are all reported here — when
    # routing loads, against the freshly loaded class set.
    module Routing
      @tables = {}
      @version = 0
      @mutex = Mutex.new

      class << self
        def reset!
          @mutex.synchronize do
            @version += 1
            @tables = {}
          end
        end

        # value => concrete class map for a dispatcher, memoized until
        # reset_routing!.
        #
        # The table is built OUTSIDE the mutex: enumerating the registry
        # can autoload webhook classes (Zeitwerk resolves constants during
        # the reachability check), and a loading class body calls
        # on/route → reset! — holding a non-reentrant lock across that
        # would deadlock. The version counter detects a reset that
        # happened mid-build (a class loaded while we were looking) and
        # rebuilds against the fresh set instead of memoizing a stale
        # table.
        def table_for(dispatcher)
          5.times do
            table, version = @mutex.synchronize { [@tables[dispatcher], @version] }
            return table if table

            built = build_table(dispatcher)
            memoized = @mutex.synchronize do
              @tables[dispatcher] = built if @version == version
            end
            return built if memoized
          end

          # Classes are being defined faster than we can build — serve the
          # freshest build without memoizing it.
          build_table(dispatcher)
        end

        # Validation for a single-webhook endpoint owner: it matches
        # everything itself, so nothing may declare `on` beneath it.
        def validate_single!(owner)
          shadowing = descendants_of(owner).select { |k| k._webhook_role == :concrete && k._webhook_on_values.any? }
          if shadowing.any?
            raise ArgumentError,
              "#{owner.name} owns an endpoint without `route`, but " \
              "#{shadowing.map(&:name).sort.join(", ")} declare(s) `on` beneath it. " \
              "A single-webhook endpoint matches every delivery itself — declare `route` on " \
              "#{owner.name} to dispatch, or remove the `on` declarations."
          end

          owner._webhook_validate_async_requirements!
        end

        private

        def build_table(dispatcher)
          table = {}
          descendants_of(dispatcher).each do |klass|
            next if owned_by_other_dispatcher?(klass, dispatcher)

            if klass._webhook_local_verify?
              raise ArgumentError,
                "#{klass.name} declares `verify` under the #{dispatcher.name} dispatcher. " \
                "Verification runs on #{dispatcher.name}'s endpoint before routing, so this " \
                "verifier can never run — declare it on #{dispatcher.name}."
            end

            case klass._webhook_role
            when :concrete
              klass._webhook_validate_async_requirements!
              klass._webhook_on_values.each do |value|
                if (existing = table[value])
                  raise ArgumentError,
                    "#{dispatcher.name} routes #{value.inspect} to both #{existing.name} and " \
                    "#{klass.name}. Each `on` value under a dispatcher must belong to exactly " \
                    "one webhook class."
                end
                table[value] = klass
              end
            when :abstract, :dispatcher
              # abstract bases carry shared declarations; nested dispatchers
              # own their own endpoints and are rejected at declaration.
            else
              raise ArgumentError,
                "#{klass.name} sits under the #{dispatcher.name} dispatcher but declares " \
                "neither `on` nor `abstract`. Declare `on \"<event>\"` to receive deliveries, " \
                "or `abstract` if it is a shared base."
            end
          end
          table.freeze
        end

        def descendants_of(owner)
          Webhook.send(:_registered_webhook_classes).select { |k| k < owner }.sort_by(&:name)
        end

        # A class under a nested dispatcher belongs to that dispatcher's
        # table, not this one's. Nested dispatchers are rejected at
        # declaration time, but reload edge cases keep this guard honest.
        def owned_by_other_dispatcher?(klass, dispatcher)
          ancestor = klass.superclass
          while ancestor && ancestor != dispatcher && ancestor != Webhook
            return true if ancestor._webhook_role == :dispatcher

            ancestor = ancestor.superclass
          end
          false
        end
      end
    end
  end
end
