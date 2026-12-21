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
        validate_round_trip!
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
        job = enqueue(Operation::DirectJob, params: serialized_params)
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
        job = begin
          enqueue(Operation::TicketJob, record_pk: record.id.to_s)
        rescue
          # Nothing was queued, so the pending record would never complete.
          # Only enqueue failures land here: once the job is queued, its
          # worker needs the record even if a notification subscriber raises.
          discard_unqueued_ticket(record)
          raise
        end
        notify_enqueued(execution_id: ctx_id, ticketed: true)
        Operation::Ticket.new(record: record, job: job)
      end

      def discard_unqueued_ticket(record)
        record.destroy
      rescue => e
        Dex.warn("Failed to clean up pending ticket record #{record.id}: #{e.message}")
      end

      # perform_later returns false instead of raising when a before_enqueue
      # callback aborts or the adapter raises ActiveJob::EnqueueError.
      def enqueue(job_class, **payload)
        job = apply_options(job_class).perform_later(**{
          class_name: operation_class_name,
          **payload,
          trace: Dex::Trace.dump,
          meta: serialized_meta,
          identity: Dex::Identity.envelope
        }.compact)
        return job if job

        raise ActiveJob::EnqueueError,
          "#{operation_class_name} was not enqueued: ActiveJob reported the enqueue as failed " \
          "(a before_enqueue callback aborted it, or the queue adapter could not accept it)."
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
          "async schedule conflict for #{Dex.label(@operation.class)}: " \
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
        validate_serializable!(@operation.props_to_h, "params")
      end

      # The worker rebuilds each prop from JSON and constructs the operation
      # again, so a value must survive serialization, conversion back and
      # the prop's coercion block unchanged. Checked before enqueueing.
      def validate_round_trip!
        @operation.class.literal_properties.each do |prop|
          value = PropsSetup.read(@operation, prop)
          path = "$.#{prop.name}"
          problem = round_trip_problem(prop.type, value, path) || coercion_problem(prop, value, path)
          next unless problem

          raise ArgumentError,
            "#{Dex.label(@operation.class)} cannot be enqueued: prop :#{prop.name} " \
            "(#{Dex::TypeSerializer.to_string(prop.type)}) #{problem}. The worker rebuilds props " \
            "from JSON, so async props must be String, Integer, Float, Symbol, Date, Time, DateTime, " \
            "BigDecimal, _Boolean or _Ref(Model), _Array or _Nilable of those, or JSON data " \
            "(String keys, no Symbols). Convert the value, or call the operation inline."
        end
      end

      def round_trip_problem(type, value, path)
        return if value.nil? || type.is_a?(Literal::Types::BooleanType)
        return round_trip_problem(type.type, value, path) if type.is_a?(Literal::Types::NilableType)
        return ref_problem(value, path) if type.is_a?(Dex::RefType)

        if type.is_a?(Literal::Types::ArrayType) && value.is_a?(Array)
          value.each_with_index do |element, index|
            problem = round_trip_problem(type.type, element, "#{path}[#{index}]")
            return problem if problem
          end
          return
        end

        # The worker converts these classes back from their JSON form. Any
        # other type receives the JSON value as-is, so its value must
        # already be JSON data that parses back unchanged.
        return scalar_problem(type, value, path) if type.is_a?(Class) && op_class._serialized_coercions.key?(type)

        json_problem(value, path)
      end

      def ref_problem(record, path)
        return unless record.respond_to?(:id) && record.id.nil?

        "holds a record without an ID at #{path}, so the worker cannot load it. Save the record first"
      end

      def scalar_problem(type, value, path)
        restored = op_class.send(:_coerce_value, type, op_class.send(:_serialize_value, type, value))
        return if restored == value

        "holds a #{value.class} at #{path} that JSON cannot carry exactly (it would arrive as a different value)"
      rescue ArgumentError, TypeError
        "holds a #{value.class} at #{path} that the worker cannot parse back"
      end

      # A prop's coercion block runs again in the worker, on the value
      # rebuilt from JSON. A block that is not idempotent would change it.
      # Ref props are skipped: their coercion loads records by ID.
      def coercion_problem(prop, value, path)
        return if prop.coercion.nil? || value.nil? || Dex::RefType.ref?(prop.type)

        serialized = op_class.send(:_serialize_value, prop.type, value)
        restored = op_class.send(:_coerce_value, prop.type, serialized)
        return if @operation.instance_exec(restored, &prop.coercion) == value

        "has a coercion block that changes the value rebuilt at #{path}. Make the block return its input " \
          "unchanged when it is already coerced"
      rescue
        "has a coercion block that fails on the value rebuilt at #{path}. Make the block accept " \
          "already-coerced input"
      end

      def op_class = @operation.class

      def json_problem(value, path)
        return if Dex::Wire::Strict.call(value) == value

        "holds Symbols at #{path}, which come back from JSON as Strings"
      rescue Dex::Wire::UnsafeValue => e
        reason = e.message.delete_suffix(" (at #{e.path})")
        "holds a value JSON cannot carry at #{path}#{e.path.delete_prefix("$")}: #{reason}"
      end

      def serialized_meta
        meta = @operation.meta
        return nil if meta.empty?

        validate_serializable!(meta, "meta")
      end

      # The job payload crosses a queue, so it must be strict JSON data.
      # The original hash is enqueued, not Strict's normalized copy, so
      # Symbol keys in meta survive the round trip.
      def validate_serializable!(hash, label)
        Dex::Wire::Strict.call(hash)
        hash
      rescue Dex::Wire::UnsafeValue => e
        raise ArgumentError,
          "#{Dex.label(@operation.class)} cannot be enqueued: async #{label} must be JSON-serializable. " \
          "#{e.message}"
      end
    end
  end
end
