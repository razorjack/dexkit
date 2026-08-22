# frozen_string_literal: true

module Dex
  class Webhook
    # Lazy-loaded ActiveJob worker (same pattern as Dex::Event::Processor).
    #
    # The job receives the delivery key and its claim token, never a live
    # request. On the worker: renew the lease (a fenced renewal means a
    # takeover happened — drop), re-extract and revalidate props from the
    # snapshot against the current contract, restore identity through the
    # identity contract, run the trusted pipeline, and finalize the claim.
    # Retries are self-managed re-enqueues (never ActiveJob retry_on) so
    # attempts and next_retry_at land on the claim.
    def self.const_missing(name)
      return super unless name == :Job && defined?(ActiveJob::Base)

      const_set(:Job, Class.new(ActiveJob::Base) do
        def perform(delivery_key:, claim_token:, webhook_class:, attempt: 1)
          store = Dex.configuration.webhook_store
          unless store
            raise ArgumentError,
              "Dex::Webhook::Job ran but no webhook_store is configured on this worker. " \
              "Configure Dex.configuration.webhook_store in an initializer loaded by workers."
          end

          adapter = Dex::Webhook::Store.adapter_for(store)
          record = adapter.find(store, delivery_key)
          unless record
            Dex.warn("Webhook delivery #{delivery_key} vanished before the worker ran — dropping.")
            return
          end

          # The persisted claim, not the queue payload, decides what runs:
          # a modified job with a valid key/token must not execute another
          # class against this snapshot (and derive that class's actor).
          if webhook_class && webhook_class != record.webhook_class
            raise ArgumentError,
              "Dex::Webhook::Job was enqueued for #{webhook_class}, but delivery " \
              "#{delivery_key} belongs to #{record.webhook_class.inspect} — refusing to run."
          end

          klass = Dex::Webhook::Delivery.resolve_class(record.webhook_class)
          unless klass
            raise ArgumentError,
              "#{record.webhook_class} is no longer a Dex::Webhook class — a deploy removed " \
              "or renamed it while its deliveries were queued. The claim stays leased and " \
              "recover will retry it once the class exists again."
          end

          # Consume-once: exchange the queued token for a worker-specific
          # one. A duplicate queue delivery (or a claim taken over by
          # recover/redelivery) finds the token spent and drops its work.
          claim = Dex::Webhook::Delivery.acquire(
            { record: record, token: claim_token, store: store }
          )
          return unless claim

          claim[:record] = adapter.find(store, delivery_key)
          run = Dex::Webhook::Delivery.with_heartbeat(claim) do
            Dex::Webhook::Delivery.run_from_claim(klass, claim)
          end

          if run.outcome.status == :failed
            handle_failure(klass, claim, run, attempt)
          else
            Dex::Webhook::Delivery.finalize(claim, run.outcome)
            Dex::Webhook::Delivery.notify_worker_finished(klass, claim, run, attempt: attempt)
          end
        end

        private

        def handle_failure(klass, claim, run, attempt)
          outcome = run.outcome
          config = klass._webhook_retry_config
          budget = config ? config[:count] : 0

          if attempt <= budget
            delay = compute_delay(config, attempt)
            Dex::Webhook::Delivery.fail_claim(claim,
              code: outcome.code&.to_s, exception: outcome.exception,
              next_retry_at: Time.now.utc + delay)
            # The retry is a fresh job, so the queue backend records this
            # run as a success — this notification is the failure signal
            # for retried attempts.
            Dex::Instrumentation.notify(:webhook_retrying,
              class: klass,
              delivery_key: claim[:record].key,
              attempt_number: attempt,
              delay: delay,
              code: outcome.code,
              error: outcome.exception)
            Dex::Webhook::Delivery.notify_worker_finished(klass, claim, run, attempt: attempt)
            Dex::Webhook::Delivery.enqueue(klass, claim, attempt: attempt + 1, wait: delay)
          else
            Dex::Webhook::Delivery.fail_claim(claim,
              code: outcome.code&.to_s, exception: outcome.exception, next_retry_at: nil)
            Dex::Webhook::Delivery.notify_terminal_failure(klass, claim, outcome, attempt: attempt)
            Dex::Webhook::Delivery.notify_worker_finished(klass, claim, run, attempt: attempt)
            raise outcome.exception if outcome.exception
          end
        end

        def compute_delay(config, attempt)
          wait = config && config[:wait]
          case wait
          when Numeric then wait
          when Proc then wait.call(attempt)
          else 2**(attempt - 1) # exponential backoff
          end
        end
      end)
    end
  end
end
