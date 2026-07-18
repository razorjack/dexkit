# frozen_string_literal: true

module Dex
  class Operation
    class AsyncProxy
      def initialize(operation, **runtime_options)
        @operation = operation
        @runtime_options = runtime_options
      end

      def call
        ensure_active_job_loaded!
        validate_named_class!
        validate_schedule_conflict!
        authorize_enqueue!
        if Dex.ticket_class
          enqueue_with_ticket
        else
          enqueue_direct
        end
      end

      def call!(*)
        raise NoMethodError,
          "async operations return a Ticket, not a raw value. " \
          "For strict retrieval, call ticket.wait!(timeout) on the returned Ticket."
      end

      private

      # The enqueue-time authorization check: evaluated fresh against the current
      # identity, so a denied enqueue fails fast. Execution re-runs the
      # evaluation in the worker regardless. A :protected operation without a
      # principal_loader can never carry authority across the queue —
      # reject at enqueue rather than fail closed later in the worker.
      def authorize_enqueue!
        Dex::Authorize::Evaluator.call!(@operation, phase: :enqueue)
        return unless @operation.class.authorization == :protected
        return if Dex.configuration.principal_loader

        raise ArgumentError,
          "#{operation_class_name} is :protected but no principal_loader is configured — " \
          "identity cannot cross the queue, so the worker would always fail closed. " \
          "Configure config.principal_loader to enable async identity transport."
      end

      def enqueue_direct
        job = apply_options(Operation::DirectJob)
        payload = {
          class_name: operation_class_name,
          params: serialized_params,
          trace: Dex::Trace.dump,
          meta: serialized_meta,
          identity: Dex::Identity.envelope
        }
        job = job.perform_later(**payload.compact)
        notify_enqueued(execution_id: nil, ticketed: false)
        Operation::Ticket.new(record: nil, job: job)
      end

      def enqueue_with_ticket
        validate_ticket_class!
        ctx_id = Dex::Id.generate("op_")
        record = Dex.ticket_class.create!(
          execution_id: ctx_id,
          name: operation_class_name,
          params: serialized_params,
          status: "pending"
        )
        begin
          job = apply_options(Operation::TicketJob)
          payload = {
            class_name: operation_class_name,
            record_pk: record.id.to_s,
            trace: Dex::Trace.dump,
            meta: serialized_meta,
            identity: Dex::Identity.envelope
          }
          job = job.perform_later(**payload.compact)
          notify_enqueued(execution_id: ctx_id, ticketed: true)
          Operation::Ticket.new(record: record, job: job)
        rescue => e
          begin
            record.destroy
          rescue => destroy_error
            Dex.warn("Failed to clean up pending ticket record #{record.id}: #{destroy_error.message}")
          end
          raise e
        end
      end

      # Enqueuing is the only observable moment for fire-and-forget async
      # (no ticket_class); this notification reports it. Payload is built
      # only when someone is listening.
      def notify_enqueued(execution_id:, ticketed:)
        return unless Dex::Instrumentation.interested?(:operation_enqueued)

        Dex::Instrumentation.notify(:operation_enqueued,
          class: @operation.class,
          execution_id: execution_id,
          queue: queue,
          scheduled_in: scheduled_in,
          scheduled_at: scheduled_at,
          ticketed: ticketed,
          trace_id: Dex::Trace.trace_id)
      end

      def apply_options(job_class)
        options = {}
        options[:queue] = queue if queue
        options[:wait_until] = scheduled_at if scheduled_at
        options[:wait] = scheduled_in if scheduled_in
        options.empty? ? job_class : job_class.set(**options)
      end

      def ensure_active_job_loaded!
        return if defined?(ActiveJob::Base)

        raise LoadError, "ActiveJob is required for async operations. Add 'activejob' to your Gemfile."
      end

      def validate_named_class!
        return if @operation.class.name

        raise ArgumentError,
          "Cannot enqueue an anonymous operation class with async: the job payload references " \
          "the operation by class name, so the worker cannot reconstruct it. " \
          "Assign the class to a constant first."
      end

      # Merged-declaration conflicts are caught at declaration time by
      # AsyncWrapper.validate_merged_schedule!; this catches the cross-level
      # case where a class-level default and a runtime option collide.
      def validate_schedule_conflict!
        return unless scheduled_at && scheduled_in

        raise ArgumentError,
          "async schedule conflict for #{@operation.class.name || @operation.class}: " \
          "both in: and at: are set (class-level async defaults merge with runtime options). " \
          "Use only one; pass in: nil (or at: nil) to clear the class-level default."
      end

      def validate_ticket_class!
        klass = Dex.ticket_class
        cached = self.class.instance_variable_get(:@_ticket_class_validated)
        return if cached == klass.object_id

        missing_fields = %w[execution_id name status params result error_code error_message error_details]
          .reject do |f|
            klass.method_defined?(f) || (klass.respond_to?(:column_names) && klass.column_names.include?(f))
          end

        if missing_fields.any?
          raise ArgumentError,
            "ticket_class #{klass} is missing required fields: #{missing_fields.join(", ")}. " \
            "Add these columns to your model's table. " \
            "See the async documentation for the required ticket model protocol."
        end

        instance_methods = %w[update! reload]
        missing_methods = instance_methods.reject { |m| klass.method_defined?(m) }
        if missing_methods.any?
          raise ArgumentError,
            "ticket_class #{klass} instances must respond to: #{missing_methods.join(", ")}. " \
            "These are standard ActiveRecord/Mongoid methods."
        end

        self.class.instance_variable_set(:@_ticket_class_validated, klass.object_id)
      end

      def merged_options
        @operation.class.settings_for(:async).merge(@runtime_options)
      end

      def queue = merged_options[:queue]
      def scheduled_at = merged_options[:at]
      def scheduled_in = merged_options[:in]
      def operation_class_name = @operation.class.name

      def serialized_params
        @serialized_params ||= begin
          hash = @operation._props_as_json
          validate_serializable!(hash)
          hash
        end
      end

      def serialized_meta
        meta = @operation.instance_variable_defined?(:@_dex_meta) ? @operation.instance_variable_get(:@_dex_meta) : nil
        return nil unless meta&.any?

        validate_serializable!(meta, path: "meta")
        meta
      end

      def validate_serializable!(hash, path: "")
        hash.each do |key, value|
          validate_serializable_value!(value, path.empty? ? key.to_s : "#{path}.#{key}")
        end
      end

      def validate_serializable_value!(value, path)
        case value
        when String, Symbol, Integer, Float, NilClass, TrueClass, FalseClass
          # JSON-safe as-is
        when Hash
          value.each { |key, nested| validate_serializable_value!(nested, "#{path}.#{key}") }
        when Array
          value.each_with_index { |item, index| validate_serializable_value!(item, "#{path}.#{index}") }
        else
          raise ArgumentError,
            "Param '#{path}' (#{value.class}) is not JSON-serializable. " \
            "Async operations require all params to be serializable."
        end
      end
    end
  end
end
