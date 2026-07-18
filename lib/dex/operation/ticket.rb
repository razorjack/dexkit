# frozen_string_literal: true

module Dex
  class Operation
    class Ticket
      WAIT_MAX_RECOMMENDED = 10

      attr_reader :record, :job

      def initialize(record:, job:)
        @record = record
        @job = job
      end

      def self.from_record(record)
        raise ArgumentError, "from_record requires a record, got nil" unless record

        new(record: record, job: nil)
      end

      # --- Delegated accessors ---

      def id
        require_record!("id")
        record.id
      end

      def execution_id
        require_record!("execution_id")
        record.execution_id
      end

      def operation_name
        require_record!("operation_name")
        record.name
      end

      def status
        require_record!("status")
        record.status
      end

      def error_code
        require_record!("error_code")
        record.error_code
      end

      def error_message
        require_record!("error_message")
        record.error_message
      end

      def error_details
        require_record!("error_details")
        record.error_details
      end

      # --- Predicates ---

      def completed?
        status == "completed"
      end

      def error?
        status == "error"
      end

      def failed?
        status == "failed"
      end

      def denied?
        status == "denied"
      end

      def pending?
        status == "pending"
      end

      def running?
        status == "running"
      end

      def terminal?
        completed? || error? || failed? || denied?
      end

      def recorded?
        !record.nil?
      end

      # --- Reload ---

      def reload
        require_record!("reload")
        record.reload
        self
      end

      # --- Outcome reconstruction ---

      def outcome
        require_record!("outcome")

        klass = record.name&.safe_constantize

        case status
        when "denied"
          raise reconstruct_denial
        when "completed"
          value = begin
            ResultCoder.decode(record.result, klass)
          rescue
            ResultCoder.unwrap(record.result)
          end
          Dex::Ok.new(symbolize_keys(value), source: klass)
        when "error"
          code = record.error_code&.to_sym
          message = record.error_message
          details = record.error_details
          details = symbolize_keys(details) if details.is_a?(Hash)
          Dex::Err.new(Dex::Error.new(code, message, details: details), source: klass)
        end
      end

      # --- Wait ---

      def wait(timeout, interval: 0.2)
        validate_wait_args!(timeout, interval)

        if timeout.to_f > WAIT_MAX_RECOMMENDED
          Dex.warn(
            "Ticket#wait called with #{timeout}s timeout. " \
            "Speculative sync is designed for short waits (under #{WAIT_MAX_RECOMMENDED}s). " \
            "Consider client-side polling for long-running operations."
          )
        end

        interval_fn = interval.respond_to?(:call) ? interval : ->(_) { interval }
        deadline = monotonic_now + timeout.to_f
        attempt = 0

        loop do
          if terminal?
            result = outcome
            raise build_operation_failed unless result
            return result
          end

          remaining = deadline - monotonic_now
          return nil if remaining <= 0

          pause = [interval_fn.call(attempt).to_f, 0.01].max
          sleep [pause, remaining].min
          attempt += 1
          reload
        end
      end

      def wait!(timeout, **opts)
        result = wait(timeout, **opts)
        raise Dex::Timeout.new(timeout: timeout, ticket_id: id, operation_name: operation_name) unless result
        return result.value if result.ok?

        raise result.error
      end

      # --- to_param ---

      def to_param
        require_record!("to_param")
        record.to_param
      end

      # --- as_json ---

      def as_json(*)
        require_record!("as_json")

        data = { "id" => id.to_s, "execution_id" => execution_id, "name" => operation_name, "status" => status }

        case status
        when "completed"
          result = ResultCoder.unwrap(record.result)
          data["result"] = result unless result.nil?
        when "error"
          data["error"] = {
            "code" => record.error_code,
            "message" => record.error_message,
            "details" => record.error_details
          }.compact
        end
        # "denied" deliberately exposes nothing beyond the redacted base
        # fields — no denial detail leaves the ticket through as_json.

        data
      end

      # --- inspect ---

      def inspect
        if record
          "#<Dex::Operation::Ticket #{operation_name} id=#{id.inspect} status=#{status.inspect}>"
        else
          "#<Dex::Operation::Ticket (untracked) job=#{job&.class&.name}>"
        end
      end

      private

      def require_record!(method)
        return if record

        raise ArgumentError,
          "#{method} requires a ticket_class to be configured. " \
          "Set Dex.configure { |c| c.ticket_class = YourTicketModel }."
      end

      def validate_wait_args!(timeout, interval)
        unless record
          raise ArgumentError,
            "wait requires a ticket_class to be configured. " \
            "Set Dex.configure { |c| c.ticket_class = YourTicketModel } to enable ticket tracking."
        end
        unless valid_duration?(timeout) && timeout.to_f > 0
          raise ArgumentError, "timeout must be a positive Numeric, got: #{timeout.inspect}"
        end
        if !interval.respond_to?(:call) && !(valid_duration?(interval) && interval.to_f > 0)
          raise ArgumentError, "interval must be a positive number or a callable, got: #{interval.inspect}"
        end
      end

      # Rebuilds the Dex::NotAuthorized a denied worker recorded, from the
      # safe reconstruction data (reduced identity and target descriptor
      # only). Columns may be absent or sparse — degrade gracefully.
      def reconstruct_denial
        details = record.respond_to?(:error_details) ? record.error_details : nil
        details = {} unless details.is_a?(Hash)

        actor = HashAccess.fetch(details, :actor)
        target = HashAccess.fetch(details, :target)
        action = HashAccess.fetch(details, :action)

        Dex::NotAuthorized.new(
          operation: HashAccess.fetch(details, :operation) || record.name,
          action: action&.to_sym,
          actor_descriptor: symbolize_keys(actor),
          target_descriptor: symbolize_keys(target)
        )
      end

      def build_operation_failed
        Dex::OperationFailed.new(
          operation_name: record.name || "Unknown",
          exception_class: record.error_code || "Unknown",
          exception_message: record.error_message || "(no message recorded)"
        )
      end

      def valid_duration?(value)
        return true if value.is_a?(Numeric)
        return true if defined?(ActiveSupport::Duration) && value.is_a?(ActiveSupport::Duration)

        false
      end

      def symbolize_keys(value)
        case value
        when Hash
          value.each_with_object({}) { |(k, v), h| h[k.to_sym] = symbolize_keys(v) }
        when Array
          value.map { |v| symbolize_keys(v) }
        else
          value
        end
      end

      def monotonic_now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end
    end
  end
end
