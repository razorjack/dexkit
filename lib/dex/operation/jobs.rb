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
    # Denials are discarded, never retried — instrumentation has already
    # fired. Loader exceptions propagate raw: an outage is retryable,
    # a revocation is not, and the two must never blur.
    def self.const_missing(name)
      return super unless defined?(ActiveJob::Base)

      case name
      when :DirectJob
        const_set(:DirectJob, Class.new(ActiveJob::Base) do
          discard_on Dex::NotAuthorized
          discard_on Dex::Authorize::ScopedRefNotFound

          def perform(class_name:, params:, trace: nil, meta: nil, identity: nil)
            klass = class_name.constantize
            Dex::Trace.restore(trace) do
              Dex::Identity.with_restored(identity, operation: class_name) do
                op = klass.new(**klass.send(:_coerce_serialized_hash, params))
                op.instance_variable_set(:@_dex_meta, meta) if meta
                op.call!
              end
            end
          rescue Dex::Authorize::ScopedRefNotFound => e
            Operation.notify_worker_denial(class_name, e, trace, identity: identity)
            raise
          end
        end)
      when :TicketJob
        const_set(:TicketJob, Class.new(ActiveJob::Base) do
          discard_on Dex::NotAuthorized
          discard_on Dex::Authorize::ScopedRefNotFound

          def perform(class_name:, record_pk:, trace: nil, meta: nil, identity: nil)
            klass = class_name.constantize
            record = Dex.ticket_class.find(record_pk)

            Dex::Trace.restore(trace) do
              Dex::Identity.with_restored(identity, operation: class_name) do
                params = klass.send(:_coerce_serialized_hash, record.params || {})

                op = klass.new(**params)
                op.instance_variable_set(:@_dex_execution_id, record.execution_id)
                op.instance_variable_set(:@_dex_ticketed, true)
                op.instance_variable_set(:@_dex_meta, meta) if meta

                safe_update(record, status: "running")

                result = op.call!
                safe_update(record,
                  status: "completed",
                  result: Operation::ResultCoder.encode(result, klass))
              end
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
            raise
          rescue => e
            safe_update(record,
              status: "failed",
              error_code: e.class.name,
              error_message: e.message)
            raise
          end

          private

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
      when :Job
        const_set(:Job, const_get(:DirectJob))
      else
        super
      end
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
