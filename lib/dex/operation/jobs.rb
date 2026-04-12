# frozen_string_literal: true

module Dex
  class Operation
    # Job classes are defined lazily when ActiveJob is loaded
    def self.const_missing(name)
      return super unless defined?(ActiveJob::Base)

      case name
      when :DirectJob
        const_set(:DirectJob, Class.new(ActiveJob::Base) do
          def perform(class_name:, params:, trace: nil, meta: nil)
            klass = class_name.constantize
            op = klass.new(**klass.send(:_coerce_serialized_hash, params))
            op.instance_variable_set(:@_dex_meta, meta) if meta
            Dex::Trace.restore(trace) { op.call! }
          end
        end)
      when :TicketJob
        const_set(:TicketJob, Class.new(ActiveJob::Base) do
          def perform(class_name:, record_pk:, trace: nil, meta: nil)
            klass = class_name.constantize
            record = Dex.ticket_class.find(record_pk)
            params = klass.send(:_coerce_serialized_hash, record.params || {})

            op = klass.new(**params)
            op.instance_variable_set(:@_dex_execution_id, record.execution_id)
            op.instance_variable_set(:@_dex_ticketed, true)
            op.instance_variable_set(:@_dex_meta, meta) if meta

            safe_update(record, status: "running")

            result = Dex::Trace.restore(trace) { op.call! }
            safe_update(record,
              status: "completed",
              result: Operation::ResultCoder.encode(result, klass))
          rescue Dex::Error => e
            safe_update(record,
              status: "error",
              error_code: e.code.to_s,
              error_message: e.message,
              error_details: Operation::ResultCoder.sanitize(e.details))
            raise
          rescue => e
            safe_update(record,
              status: "failed",
              error_code: e.class.name,
              error_message: e.message)
            raise
          end

          private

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
  end
end
