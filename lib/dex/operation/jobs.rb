# frozen_string_literal: true

module Dex
  class Operation
    # Job classes are defined lazily when ActiveJob is loaded.
    #
    # Worker order is a security contract: restore trace history →
    # resolve the identity envelope through the app's principal_loader
    # (fresh authority, never queued claims) → coerce params (scoped refs
    # resolve under the fresh authority) → instantiate → execute (the
    # evaluator re-runs under current policy state).
    #
    # Denials and business errors (Dex::Error) are discarded, never
    # retried — instrumentation has already fired, and the same input
    # produces the same outcome. Other exceptions retry when the operation
    # declares `retries`; once those run out, they propagate to the queue
    # backend. Loader exceptions propagate raw: an outage is retryable,
    # a revocation is not, and the two must never blur.
    def self.const_missing(name)
      return super unless defined?(ActiveJob::Base)

      case name
      when :DirectJob
        const_set(:DirectJob, Class.new(ActiveJob::Base) do
          discard_on Dex::NotAuthorized
          discard_on Dex::Authorize::ScopedRefNotFound

          def perform(class_name:, params:, trace: nil, meta: nil, identity: nil, attempt_number: 1)
            # A frozen copy, so an attempt that mutates its inputs cannot
            # change what the retry receives.
            payload = Dex::Deep.frozen_copy(
              { class_name: class_name, params: params, trace: trace, meta: meta, identity: identity }.compact
            )
            klass = Operation.job_operation(class_name)
            Dex::Identity.restore_worker(trace: trace, identity: identity, operation: class_name) do
              op = klass.new(**klass.send(:_coerce_serialized_hash, params))
              op.send(:_call_with, meta: meta)
            end
          rescue Dex::Authorize::ScopedRefNotFound => e
            Operation.notify_worker_denial(class_name, e, trace, identity: identity)
            raise
          rescue Dex::NotAuthorized
            raise
          rescue Dex::Error
            # The operation's answer, not a failure of the job. Matched here
            # rather than with discard_on, which also matches exceptions
            # whose cause is a Dex::Error.
            nil
          rescue => e
            raise e unless Operation.retry_async(self, klass, e, attempt_number, payload: payload, execution_id: nil)
          end
        end)
      when :TicketJob
        const_set(:TicketJob, Class.new(ActiveJob::Base) do
          discard_on Dex::NotAuthorized
          discard_on Dex::Authorize::ScopedRefNotFound

          def perform(class_name:, record_pk:, trace: nil, meta: nil, identity: nil, attempt_number: 1)
            payload = Dex::Deep.frozen_copy(
              { class_name: class_name, record_pk: record_pk, trace: trace, meta: meta, identity: identity }.compact
            )
            record = Dex.ticket_class.find(record_pk)
            klass = Operation.job_operation(class_name)

            Dex::Identity.restore_worker(trace: trace, identity: identity, operation: class_name) do
              params = klass.send(:_coerce_serialized_hash, record.params || {})
              op = klass.new(**params)

              safe_update(record, status: "running")

              result = op.send(:_call_with, execution_id: record.execution_id, meta: meta)
              safe_update(record,
                status: "completed",
                result: Operation::ResultCoder.encode(result, klass))
            end
          rescue Dex::NotAuthorized => e
            record_denial(record, class_name, e, trace)
            raise
          rescue Dex::Authorize::ScopedRefNotFound => e
            Operation.notify_worker_denial(class_name, e, trace, identity: identity)
            record_denial(record, class_name, Dex::NotAuthorized.new(
              operation: class_name,
              actor_descriptor: identity && Dex::Identity.envelope_descriptor(identity),
              target_descriptor: { class: e.model.to_s }
            ), trace)
            raise
          rescue Dex::Error => e
            safe_update(record,
              status: "error",
              error_code: e.code.to_s,
              error_message: e.message,
              error_details: Dex::Wire::Sanitizer.call(e.details))
            nil
          rescue => e
            begin
              retried = Operation.retry_async(self, klass, e, attempt_number,
                payload: payload, execution_id: record&.execution_id) do
                # Before enqueueing, so a fast retry's own status update wins.
                safe_update(record, status: "pending") if record
              end
            rescue
              record_failure(record, e)
              raise
            end
            return if retried

            record_failure(record, e)
            raise e
          end

          private

          def record_failure(record, error)
            return unless record

            safe_update(record, status: "failed", error_code: error.class.name, error_message: error.message)
          end

          # Safe reconstruction data only: operation name, action, reduced
          # actor identity, target descriptor, execution/trace ids.
          def record_denial(record, class_name, denial, trace)
            safe_update(record,
              status: "denied",
              error_code: "not_authorized",
              error_message: denial.message,
              error_details: Dex::Wire::Sanitizer.call({
                operation: denial.operation || class_name,
                action: denial.action,
                actor: denial.actor_descriptor,
                target: denial.target_descriptor,
                trace_id: trace && Dex::HashAccess.fetch(trace, :trace_id)
              }.compact))
          end

          def safe_update(record, **attrs)
            record.update!(**attrs)
          rescue => e
            Dex.warn("Failed to update ticket record: #{e.message}")
          end
        end)
      else
        super
      end
    end

    # Resolves a job's class_name. Only an Operation subclass may run, so a
    # stale or forged payload cannot instantiate an arbitrary constant. A
    # missing constant still raises NameError, which a deploy that has not
    # reached every worker yet can cause.
    def self.job_operation(class_name)
      klass = class_name.constantize
      return klass if klass.is_a?(Class) && klass < Dex::Operation

      raise ArgumentError,
        "#{class_name} is not a Dex::Operation subclass. Async jobs run only operations, " \
        "so check the job's class_name argument."
    end

    # Re-enqueues a failed async run when the operation declares `retries`
    # and attempts remain. The block runs before the retry is enqueued.
    # Like handler retries, each retry is a fresh job, so the queue backend
    # records the failed run as a success; :operation_retrying, emitted once
    # the retry is enqueued, is its only failure signal. Returns false when
    # no retry was enqueued.
    def self.retry_async(job, klass, error, attempt_number, payload:, execution_id:)
      config = klass.respond_to?(:settings_for) ? klass.settings_for(:async)[:retries] : nil
      return false unless config && attempt_number <= config[:count]

      delay = Dex::RetryPolicy.delay(config, attempt_number)
      yield if block_given?

      # queue_name already carries any configured queue prefix; `set(queue:)`
      # would add it a second time.
      retry_job = job.class.new(**payload, attempt_number: attempt_number + 1)
      retry_job.queue_name = job.queue_name
      retry_job.priority = job.priority
      return false unless retry_job.enqueue(wait: delay)

      Dex::Instrumentation.notify(:operation_retrying,
        class: klass,
        execution_id: execution_id,
        attempt_number: attempt_number,
        delay: delay,
        error: error)
      true
    end

    # A scoped-ref miss in a worker is a denial, not a crash — report it
    # on the denial channel before the job discards it.
    def self.notify_worker_denial(class_name, scoped_ref_miss, trace, identity: nil)
      Dex::Instrumentation.notify(:operation_denied,
        class: class_name,
        phase: :execute,
        execution_id: nil,
        trace_id: trace && Dex::HashAccess.fetch(trace, :trace_id),
        action: nil,
        actor: identity && Dex::Identity.envelope_descriptor(identity),
        target: { class: scoped_ref_miss.model.to_s })
    end
  end
end
