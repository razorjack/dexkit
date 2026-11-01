# frozen_string_literal: true

module Dex
  class Event
    # Lazy-loaded ActiveJob processor (same pattern as Operation::DirectJob)
    def self.const_missing(name)
      return super unless name == :Processor && defined?(ActiveJob::Base)

      const_set(:Processor, Class.new(ActiveJob::Base) do
        # Denials are discarded, never retried. The rescue-and-reraise
        # below must let NotAuthorized escape the handler's own retry loop
        # before this job-level discard can apply.
        discard_on Dex::NotAuthorized

        def perform(handler_class:, event_class:, payload:, metadata:, trace: nil,
          attempt_number: 1, identity: nil)
          handler = Object.const_get(handler_class)
          retry_config = handler._event_handler_retry_config

          Dex::Trace.restore(trace) do
            Dex::Identity.with_restored(identity, operation: handler_class) do
              handler._event_handle(Dex::Event.reconstruct(event_class, payload, metadata))
            end
          end
        rescue Dex::NotAuthorized
          # Never retried: a denial is a decision, not a transient failure.
          raise
        rescue => e
          if retry_config && attempt_number <= retry_config[:count]
            delay = compute_delay(retry_config, attempt_number)
            # The retry is a fresh job, so the queue backend records this run
            # as a success. This notification is the only failure signal for
            # attempts that get retried; the final attempt raises normally.
            Dex::Instrumentation.notify(
              :handler_retrying,
              class: handler,
              event_class: event_class,
              event_id: Dex::HashAccess.fetch(metadata, :id),
              attempt_number: attempt_number,
              delay: delay,
              error: e
            )
            # The identity envelope is forwarded into every retry payload —
            # retries re-enqueue, and authority must survive the chain.
            self.class.set(wait: delay).perform_later(**{
              handler_class: handler_class,
              event_class: event_class,
              payload: payload,
              metadata: metadata,
              trace: trace,
              attempt_number: attempt_number + 1,
              identity: identity
            }.compact)
          else
            raise
          end
        end

        private

        def compute_delay(config, attempt)
          wait = config[:wait]
          case wait
          when Numeric then wait
          when Proc then wait.call(attempt)
          else
            2**(attempt - 1) # exponential backoff
          end
        end
      end)
    end
  end
end
