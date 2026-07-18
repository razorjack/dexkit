# frozen_string_literal: true

module Dex
  class Operation
    module TestHelpers
      # --- Result assertions ---

      def assert_ok(result, expected = :_not_given, msg = nil, &block)
        assert result.ok?, msg || "Expected Ok, got Err:\n#{_dex_format_err(result)}"
        if expected != :_not_given
          assert_equal expected, result.value, msg || "Ok value mismatch"
        end
        yield result.value if block
        result
      end

      def assert_err(result, code = nil, message: nil, details: nil, msg: nil, &block)
        assert result.error?, msg || "Expected Err, got Ok:\n#{_dex_format_ok(result)}"
        if code
          assert_equal code, result.code, msg || "Error code mismatch.\n#{_dex_format_err(result)}"
        end
        if message
          case message
          when Regexp
            assert_match message, result.message, msg || "Error message mismatch.\n#{_dex_format_err(result)}"
          else
            assert_equal message, result.message, msg || "Error message mismatch.\n#{_dex_format_err(result)}"
          end
        end
        details&.each do |key, val|
          assert_equal val, result.details&.dig(key),
            msg || "Error details[:#{key}] mismatch.\n#{_dex_format_err(result)}"
        end
        yield result.error if block
        result
      end

      # --- Async assertions ---

      def assert_enqueues_operation(klass = nil, msg: nil, &block)
        _dex_ensure_active_job_test_helper!
        klass ||= _dex_test_subject
        before_count = enqueued_jobs.size
        yield
        new_jobs = enqueued_jobs[before_count..]
        dex_job = new_jobs.find { |j| _dex_operation_job?(j) && _dex_job_matches_class?(j, klass) }
        assert dex_job, msg || _dex_enqueue_failure_message(klass, new_jobs)
      end

      def refute_enqueues_operation(&block)
        _dex_ensure_active_job_test_helper!
        before_count = enqueued_jobs.size
        yield
        new_jobs = enqueued_jobs[before_count..]
        dex_jobs = new_jobs.select { |j| _dex_operation_job?(j) }
        assert dex_jobs.empty?,
          "Expected no operations to be enqueued, but #{dex_jobs.size} were"
      end

      # --- Authorization assertions ---

      def assert_operation_denied(klass = nil, **params, &block)
        raised = nil
        begin
          block ? block.call : klass.call(**params)
        rescue Dex::NotAuthorized => e
          raised = e
        end

        assert raised,
          "Expected #{klass || "the block"} to raise Dex::NotAuthorized, but nothing was raised"
        raised
      end

      def assert_operation_authorized(klass = nil, **params, &block)
        if block
          begin
            block.call
          rescue Dex::NotAuthorized => e
            flunk "Expected the block not to be denied, but it raised Dex::NotAuthorized: #{e.message}"
          end
        else
          assert klass.authorized?(**params),
            "Expected #{klass} to be authorized for the current principal, but it was not"
        end
      end

      # --- Guard assertions ---

      def assert_callable(*args, **params)
        klass = _dex_resolve_subject(args)
        result = klass.callable(**params)
        assert result.ok?, "Expected operation to be callable, but guards failed:\n#{_dex_format_err(result)}"
        result
      end

      def refute_callable(*args, **params)
        klass_args, codes = _dex_split_class_and_symbols(args)
        klass = _dex_resolve_subject(klass_args)
        result = klass.callable(**params)
        refute result.ok?, "Expected operation to NOT be callable, but all guards passed"
        unless codes.empty?
          failed_codes = result.details.map { |f| f[:guard] }
          codes.each do |code|
            assert_includes failed_codes, code,
              "Expected guard :#{code} to fail, but it didn't.\n  Failed guards: #{failed_codes.inspect}"
          end
        end
        result
      end

      private

      def _dex_format_err(result)
        return "(not an error)" unless result.respond_to?(:error?) && result.error?

        lines = ["  code: #{result.code.inspect}"]
        lines << "  message: #{result.message.inspect}" if result.message && result.message != result.code.to_s
        lines << "  details: #{result.details.inspect}" if result.details
        lines.join("\n")
      end

      def _dex_format_ok(result)
        return "(not ok)" unless result.respond_to?(:ok?) && result.ok?

        "  value: #{result.value.inspect}"
      end

      def _dex_split_class_and_symbols(args)
        if args.first.is_a?(Class) && args.first < Dex::Operation
          [args[0..0], args[1..]]
        else
          [[], args]
        end
      end

      def _dex_operation_job?(job)
        job[:job] == Dex::Operation::DirectJob ||
          (defined?(Dex::Operation::TicketJob) && job[:job] == Dex::Operation::TicketJob)
      end

      def _dex_job_class_name(job)
        args = job[:args]&.first
        return nil unless args.is_a?(Hash)

        args["class_name"] || args[:class_name]
      end

      def _dex_job_matches_class?(job, klass)
        return true if klass.nil?

        _dex_job_class_name(job) == klass.name
      end

      def _dex_enqueue_failure_message(klass, new_jobs)
        enqueued = new_jobs.select { |j| _dex_operation_job?(j) }.filter_map { |j| _dex_job_class_name(j) }
        expected = klass ? (klass.name || klass) : "an operation"
        if enqueued.empty?
          "Expected #{expected} to be enqueued, but no operation jobs were enqueued"
        else
          "Expected #{expected} to be enqueued, but enqueued operations were: #{enqueued.inspect}"
        end
      end

      def _dex_ensure_active_job_test_helper!
        return if respond_to?(:assert_enqueued_with)

        raise "assert_enqueues_operation requires ActiveJob::TestHelper. " \
              "Include it in your test class: `include ActiveJob::TestHelper`"
      end
    end
  end
end
