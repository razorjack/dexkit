# frozen_string_literal: true

module Dex
  class Event
    class Bus
      @_subscribers = {}
      @_mutex = Mutex.new

      class << self
        def subscribe(event_class, handler_class)
          Event.validate_event_class!(event_class)
          unless handler_class.is_a?(Class) && handler_class < Dex::Event::Handler
            raise ArgumentError, "#{handler_class.inspect} is not a Dex::Event::Handler subclass"
          end

          @_mutex.synchronize do
            @_subscribers[event_class] ||= []
            @_subscribers[event_class] |= [handler_class]
          end
        end

        def unsubscribe(event_class, handler_class)
          @_mutex.synchronize do
            list = @_subscribers[event_class]
            return unless list

            list.delete(handler_class)
            @_subscribers.delete(event_class) if list.empty?
          end
        end

        def subscribers_for(event_class)
          @_mutex.synchronize do
            @_subscribers.each_with_object([]) do |(subscribed_class, handlers), result|
              result.concat(handlers) if event_class <= subscribed_class
            end.uniq
          end
        end

        def subscribers
          @_mutex.synchronize { @_subscribers.transform_values(&:dup) }
        end

        def publish(event)
          return if Suppression.suppressed?(event.class)

          trace_data = trace_data_for(event)
          persist(event, trace_data)

          Dex::Instrumentation.notify(:event_published, event: event, trace_id: event.trace_id)

          dispatch_to_handlers(event, trace_data)
          nil
        end

        # Dispatch an event received from outside this process. Runs
        # handlers with no persistence and no :event_published notification,
        # so subscribers that forward published events (e.g., a topic
        # republisher) cannot echo received events back out. Returns the
        # dispatched event, or nil when suppressed.
        def dispatch_external(event, origin: nil)
          return if Suppression.suppressed?(event.class)

          stamped = origin ? Dex::Event._with_origin(event, origin) : event

          Dex::Instrumentation.notify(:event_received, event: stamped, origin: origin, trace_id: stamped.trace_id)

          dispatch_to_handlers(stamped, trace_data_for(stamped))
          stamped
        end

        def clear!
          @_mutex.synchronize { @_subscribers.clear }
        end

        private

        # Partition subscribers by mode, enqueue async first (fire-and-forget,
        # cheap) so a crashing inline handler can't silently drop downstream
        # async subscribers, then run inline handlers inside the restored trace.
        def dispatch_to_handlers(event, trace_data)
          handlers = subscribers_for(event.class)
          return if handlers.empty?

          override = ModeOverride.current
          async_handlers, inline_handlers = handlers.partition do |handler_class|
            (override || handler_class._event_handler_mode) == :async
          end

          async_handlers.each { |handler_class| enqueue(handler_class, event, trace_data) }

          inline_handlers.each do |handler_class|
            Dex::Trace.restore(trace_data) do
              handler_class._event_handle(event)
            end
          end
        end

        def persist(event, trace_data)
          store = Dex.configuration.event_store
          return unless store

          actor = actor_from_trace(trace_data[:frames])
          attrs = safe_store_attributes(store, {
            id: event.id,
            trace_id: event.trace_id,
            actor_type: actor&.dig(:actor_type),
            actor_id: actor&.dig(:id),
            trace: trace_data[:frames],
            event_type: event.class.name,
            payload: event._props_as_json,
            metadata: event.metadata.as_json
          })

          store.create!(**attrs)
        rescue => e
          Dex.warn("Event: Failed to persist event: #{e.message}")
        end

        # The job payload carries class names, so anonymous classes cannot
        # survive the round-trip. Fail at publish, not in the worker.
        def enqueue(handler_class, event, trace_data)
          if handler_class.name.nil?
            raise ArgumentError,
              "Cannot enqueue anonymous handler class #{handler_class.inspect} for async dispatch. " \
              "The job payload carries the class name; assign the handler to a constant."
          end
          if event.class.name.nil?
            raise ArgumentError,
              "Cannot enqueue anonymous event class #{event.class.inspect} for async dispatch. " \
              "The job payload carries the class name; assign the event class to a constant."
          end

          # The identity envelope is captured at publish time — an
          # after_commit deferral must not read whatever identity happens
          # to be ambient when the transaction commits.
          identity = Dex::Identity.envelope
          enqueue_after_commit do
            Dex::Event::Processor.perform_later(**{
              handler_class: handler_class.name,
              event_class: event.class.name,
              payload: event._props_as_json,
              metadata: event.metadata.as_json,
              trace: trace_data,
              identity: identity
            }.compact)
          end
        end

        # Enqueueing inside an open DB transaction defers until the outermost
        # transaction commits: the job must not race ahead of uncommitted
        # data, and on rollback the event never happened (its store row
        # rolled back too), so the job is dropped. Runs immediately when no
        # transaction is open, when the adapter cannot defer (Rails < 7.2),
        # or without ActiveRecord.
        def enqueue_after_commit(&block)
          adapter = Operation::TransactionAdapter.for(Dex.transaction_adapter)
          if adapter&.after_commit_supported?
            adapter.after_commit(&block)
          else
            yield
          end
        end

        # Frames come from Dex::Trace.dump, which always produces
        # symbol-keyed hashes with symbol :type values.
        def trace_data_for(event)
          ambient = Dex::Trace.dump
          frames = if ambient.nil?
            # No trace, but possibly an installed identity: record who
            # published, exactly as a trace start would have captured it.
            Dex::Identity.actor_frames.map(&:to_h)
          elsif ambient[:trace_id] == event.trace_id.to_s
            ambient[:frames]
          else
            # The event belongs to a different trace (a prebuilt event
            # published later). Keep only the actor frames so "who did this"
            # survives without implying the current trace caused it.
            ambient[:frames].select { |frame| frame[:type] == :actor }
          end

          {
            trace_id: event.trace_id,
            frames: frames,
            event_context: event_context_for(event)
          }
        end

        # The innermost actor frame — on whose authority the event was
        # published. Under nested with_actor the initiator would wrongly
        # be persisted as if it acted.
        def actor_from_trace(frames)
          frames.reverse_each.find { |frame| frame[:type] == :actor }
        end

        def event_context_for(event)
          {
            id: event.id,
            trace_id: event.trace_id,
            event_class: event.class.name,
            event_ancestry: event.event_ancestry
          }
        end

        def safe_store_attributes(store, attributes)
          if store.respond_to?(:column_names)
            allowed = store.column_names.to_set
            attributes.select { |key, _| allowed.include?(key.to_s) }
          elsif store.respond_to?(:fields)
            attributes.select do |key, _|
              field_name = key.to_s
              store.fields.key?(field_name) || (field_name == "id" && store.fields.key?("_id"))
            end
          else
            attributes
          end
        end
      end
    end
  end
end
