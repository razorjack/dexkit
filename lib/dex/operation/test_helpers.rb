# frozen_string_literal: true

require_relative "../test_log"

module Dex
  class Operation
    # TestWrapper has two jobs:
    #
    # 1. Stubbing: short-circuit `call!` before the pipeline runs so
    #    stub_operation can replace a real execution with a canned return
    #    value or error. This has to intercept, so it stays as a prepend.
    #
    # 2. TestLog recording: observe every operation's outcome and push
    #    an Entry onto Dex::TestLog. Pure observation, so it lives as a
    #    :operation_finished subscriber on Dex::Instrumentation.
    #    TestHelpers.setup re-registers the subscriber every test, so a
    #    test calling Dex::Instrumentation.clear! doesn't permanently wipe
    #    it.
    module TestWrapper
      @_installed = false
      @_log_subscriber = nil

      class << self
        def install!
          return if @_installed

          Dex::Operation.prepend(self)
          @_installed = true
        end

        def installed?
          @_installed
        end

        # Register the TestLog subscriber exactly once, replacing any stale
        # handle from a prior registration. Called from TestHelpers.setup.
        def ensure_log_subscriber_installed!
          Dex::Instrumentation.unsubscribe(@_log_subscriber) if @_log_subscriber
          @_log_subscriber = Dex::Instrumentation.subscribe(:operation_finished) do |_name, payload|
            _record_from_notification(payload)
          end
        end

        # Stub registry

        def stubs
          @_stubs ||= {}
        end

        def find_stub(klass)
          stubs[klass]
        end

        def register_stub(klass, **options)
          stubs[klass] = options
        end

        def clear_stub(klass)
          stubs.delete(klass)
        end

        def clear_all_stubs!
          stubs.clear
        end

        # Records a stubbed operation call to TestLog, mirroring
        # _record_from_notification but without emitting a fabricated
        # instrumentation event.
        def record_stubbed_call(operation, outcome)
          klass = operation.class
          execution_id = Dex::Id.generate("op_")
          entry = Dex::TestLog::Entry.new(
            type: "Operation",
            name: klass.name || klass.to_s,
            operation_class: klass,
            params: operation.send(:_params_for_instrumentation),
            result: outcome,
            duration: nil,
            execution_id: execution_id,
            trace_id: Dex::Trace.trace_id,
            trace: Dex::Trace.current + [
              Dex::Trace::Frame::Operation.new(
                id: execution_id,
                class_name: klass.name || klass.to_s
              )
            ]
          )
          Dex::TestLog.record(entry)
        end

        private

        def _record_from_notification(payload)
          klass = payload[:class]
          return unless klass.is_a?(Class) && klass <= Dex::Operation

          # Read trace_id from the payload, not from Dex::Trace — by the
          # time :operation_finished fires, a top-level call's Layer::Trace
          # has already auto-stopped the fiber-local trace, so the ambient
          # trace_id is nil there. ctx.trace_id (shipped in the payload) is
          # set by Layer::Trace before it pops and survives.
          entry = Dex::TestLog::Entry.new(
            type: "Operation",
            name: klass.name || klass.to_s,
            operation_class: klass,
            params: payload[:params] || {},
            result: _outcome_for_log(payload[:outcome]),
            duration: payload[:duration_ms] ? payload[:duration_ms] / 1000.0 : nil,
            execution_id: payload[:execution_id],
            trace_id: payload[:trace_id],
            trace: Dex::Trace.current + [
              Dex::Trace::Frame::Operation.new(
                id: payload[:execution_id],
                class_name: klass.name || klass.to_s
              )
            ]
          )
          Dex::TestLog.record(entry)
        end

        # Executable always emits Dex::Ok, Dex::Err, or a raw Exception in
        # the :operation_finished outcome payload. Any other shape is a
        # framework bug, not something to paper over here.
        def _outcome_for_log(outcome)
          case outcome
          when Dex::Ok, Dex::Err then outcome
          when Exception
            Dex::Err.new(
              Dex::Error.new(:exception, outcome.message, details: { exception_class: outcome.class.name })
            )
          else
            raise ArgumentError,
              "Unexpected :operation_finished outcome: #{outcome.inspect} (#{outcome.class})"
          end
        end
      end

      # Prepended onto Dex::Operation: intercept call! for stubbing only.
      # Timing, outcome capture, and TestLog recording happen via the
      # :operation_finished subscriber registered in ensure_log_subscriber_installed!.
      def call!
        stub = Dex::Operation::TestWrapper.find_stub(self.class)
        return _test_apply_stub(stub) if stub

        super
      end

      private

      # A stubbed call short-circuits the pipeline, so the real
      # :operation_finished notification never fires. Rather than fabricate
      # one (which would lie to real telemetry subscribers), record the
      # stubbed outcome straight to TestLog so spies and TestLog assertions
      # still see the call.
      def _test_apply_stub(stub)
        if stub[:error]
          err_opts = stub[:error]
          error = case err_opts
          when Symbol
            Dex::Error.new(err_opts)
          when Hash
            Dex::Error.new(err_opts[:code], err_opts[:message], details: err_opts[:details])
          end
          Dex::Operation::TestWrapper.record_stubbed_call(self, Dex::Err.new(error, source: self.class))
          raise error
        else
          value = stub[:returns]
          Dex::Operation::TestWrapper.record_stubbed_call(self, Dex::Ok.new(value, source: self.class))
          value
        end
      end
    end

    module TestHelpers
      extend Dex::Concern

      def self.included(base)
        Dex::Operation::TestWrapper.install!
        super
      end

      def setup
        super
        Dex::Trace.clear!
        Dex::TestLog.clear!
        Dex::Operation::TestWrapper.clear_all_stubs!
        Dex::Operation::TestWrapper.ensure_log_subscriber_installed!
      end

      module ClassMethods
        def testing(klass)
          @_dex_test_subject = klass
        end

        def _dex_test_subject
          return @_dex_test_subject if defined?(@_dex_test_subject) && @_dex_test_subject

          superclass._dex_test_subject if superclass.respond_to?(:_dex_test_subject)
        end
      end

      private

      def _dex_test_subject
        self.class._dex_test_subject
      end
    end
  end
end

require_relative "test_helpers/execution"
require_relative "test_helpers/assertions"
require_relative "test_helpers/stubbing"
