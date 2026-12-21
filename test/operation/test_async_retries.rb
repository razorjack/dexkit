# frozen_string_literal: true

require "test_helper"

class TestOperationAsyncRetries < Minitest::Test
  include ActiveJob::TestHelper

  def setup
    setup_test_database
    @retrying = []
    @subscription = Dex::Instrumentation.subscribe(:operation_retrying) { |_, payload| @retrying << payload }
  end

  def teardown
    Dex::Instrumentation.unsubscribe(@subscription)
    super
  end

  # --- DSL ---

  def test_retries_stores_count_and_wait
    op_class = build_operation { retries 3, wait: 10 }

    assert_equal({ count: 3, wait: 10 }, op_class.settings_for(:async)[:retries])
  end

  def test_retries_are_inherited_and_replaced
    parent = build_operation { retries 3, wait: 10 }
    child = build_operation(parent: parent) { retries 1 }

    assert_equal({ count: 3, wait: 10 }, build_operation(parent: parent).settings_for(:async)[:retries])
    assert_equal({ count: 1 }, child.settings_for(:async)[:retries])
  end

  def test_retries_keep_async_defaults
    op_class = build_operation do
      async queue: "low"
      retries 2
    end

    assert_equal({ queue: "low", retries: { count: 2 } }, op_class.settings_for(:async))
  end

  def test_rejects_invalid_retries
    op_class = build_operation { retries 2 }

    error = assert_raises(ArgumentError) { op_class.retries(0) }
    assert_match(/retries count must be a positive Integer, got: 0/, error.message)
    error = assert_raises(ArgumentError) { op_class.retries(2.5) }
    assert_match(/positive Integer, got: 2.5/, error.message)
    error = assert_raises(ArgumentError) { op_class.retries(2, wait: "10") }
    assert_match(/wait: must be a non-negative finite number of seconds or a Proc/, error.message)
    assert_raises(ArgumentError) { op_class.retries(2, wait: -1) }
    error = assert_raises(ArgumentError) { op_class.retries(2, backoff: 3) }
    assert_match(/unknown retries option\(s\): :backoff/, error.message)

    assert_equal({ count: 2 }, op_class.settings_for(:async)[:retries])
  end

  # --- DirectJob ---

  def test_failed_run_is_retried_on_the_same_queue
    define_operation(:TestRetryingOp) do
      prop :name, String
      async queue: "low"
      retries 2, wait: 10
      def perform = raise "boom"
    end

    TestRetryingOp.new(name: "x").async.call
    job = enqueued_jobs.pop
    perform_direct(job)

    retry_job = enqueued_jobs.last
    assert_equal "low", retry_job[:queue]
    assert retry_job[:at]
    assert_equal 2, job_arguments(retry_job)[:attempt_number]
    assert_equal({ "name" => "x" }, job_arguments(retry_job)[:params])

    payload = @retrying.last
    assert_equal [TestRetryingOp, 1, 10, "boom"],
      [payload[:class], payload[:attempt_number], payload[:delay], payload[:error].message]
    assert_nil payload[:execution_id]
  end

  def test_wait_proc_receives_the_attempt_number
    define_operation(:TestRetryProcOp) do
      retries 3, wait: ->(attempt) { attempt * 7 }
      def perform = raise "boom"
    end

    perform_direct_args(class_name: "TestRetryProcOp", params: {}, attempt_number: 2)
    assert_equal 14, @retrying.last[:delay]
    assert_equal 3, job_arguments(enqueued_jobs.last)[:attempt_number]
  end

  def test_last_attempt_raises
    define_operation(:TestRetryExhaustedOp) do
      retries 2
      def perform = raise "boom"
    end

    error = assert_raises(RuntimeError) do
      perform_direct_args(class_name: "TestRetryExhaustedOp", params: {}, attempt_number: 3)
    end
    assert_equal "boom", error.message
    assert_empty enqueued_jobs
    assert_empty @retrying
  end

  def test_failure_without_retries_raises
    define_operation(:TestNoRetryOp) { def perform = raise "boom" }

    assert_raises(RuntimeError) { perform_direct_args(class_name: "TestNoRetryOp", params: {}) }
    assert_empty enqueued_jobs
  end

  def test_business_error_is_discarded
    define_operation(:TestRetryBusinessErrorOp) do
      error :sold_out
      retries 3
      def perform = error!(:sold_out)
    end

    perform_direct_args(class_name: "TestRetryBusinessErrorOp", params: {})
    assert_empty enqueued_jobs
    assert_empty @retrying
  end

  def test_retry_keeps_the_prefixed_queue_name
    original_prefix = ActiveJob::Base.queue_name_prefix
    ActiveJob::Base.queue_name_prefix = "prod"
    define_operation(:TestRetryPrefixOp) do
      async queue: "low"
      retries 1
      def perform = raise "boom"
    end

    TestRetryPrefixOp.new.async.call
    job = enqueued_jobs.pop
    assert_equal "prod_low", job[:queue]
    ActiveJob::Base.execute(job.transform_keys(&:to_s).merge("job_class" => job[:job].name, "arguments" => job[:args]))

    assert_equal "prod_low", enqueued_jobs.last[:queue]
  ensure
    ActiveJob::Base.queue_name_prefix = original_prefix
  end

  def test_mutated_inputs_do_not_reach_the_retry
    define_operation(:TestRetryMutationOp) do
      prop :data, Hash
      retries 1
      def perform
        data.clear
        meta[:tags] << "mutated"
        raise "boom"
      end
    end

    TestRetryMutationOp.new(data: { "a" => 1 }).meta(tags: ["original"]).async.call
    perform_direct(enqueued_jobs.pop)

    retry_arguments = job_arguments(enqueued_jobs.last)
    assert_equal({ "a" => 1 }, retry_arguments[:params]["data"])
    assert_equal ["original"], retry_arguments[:meta][:tags]
  end

  def test_exception_caused_by_a_business_error_is_not_discarded
    define_operation(:TestRetryCausedOp) do
      def perform
        raise Dex::Error.new(:inner)
      rescue Dex::Error
        raise "wrapped"
      end
    end

    error = assert_raises(RuntimeError) { perform_direct_args(class_name: "TestRetryCausedOp", params: {}) }
    assert_equal "wrapped", error.message
  end

  def test_undeclared_nested_error_fails_the_job
    define_operation(:TestRetryInnerOp) do
      error :inner
      def perform = error!(:inner)
    end
    define_operation(:TestRetryOuterOp) do
      error :outer
      def perform = TestRetryInnerOp.call!
    end

    assert_raises(ArgumentError) { perform_direct_args(class_name: "TestRetryOuterOp", params: {}) }
  end

  def test_retry_notification_requires_a_scheduled_retry
    define_operation(:TestRetryAbortedOp) do
      retries 2
      def perform = raise "boom"
    end
    Dex::Operation::DirectJob.before_enqueue { throw :abort }

    assert_raises(RuntimeError) { perform_direct_args(class_name: "TestRetryAbortedOp", params: {}) }
    assert_empty @retrying
  ensure
    Dex::Operation::DirectJob.reset_callbacks(:enqueue)
  end

  def test_unknown_operation_class_is_not_retried
    assert_raises(NameError) { perform_direct_args(class_name: "TestMissingRetryOp", params: {}) }
    assert_empty enqueued_jobs
  end

  # --- TicketJob ---

  def test_ticketed_run_returns_to_pending_and_fails_after_the_last_attempt
    with_ticket_class do
      define_operation(:TestTicketRetryOp) do
        retries 1
        def perform = raise "boom"
      end

      ticket = TestTicketRetryOp.new.async.call
      Dex::Operation::TicketJob.perform_now(**job_arguments(enqueued_jobs.pop))

      assert ticket.reload.pending?
      assert_equal ticket.execution_id, @retrying.last[:execution_id]
      retry_arguments = job_arguments(enqueued_jobs.pop)
      assert_equal 2, retry_arguments[:attempt_number]

      assert_raises(RuntimeError) { Dex::Operation::TicketJob.perform_now(**retry_arguments) }
      assert ticket.reload.failed?
      assert_empty enqueued_jobs
    end
  end

  def test_ticket_fails_when_the_retry_cannot_be_scheduled
    with_ticket_class do
      define_operation(:TestTicketBadWaitOp) do
        retries 2, wait: ->(_attempt) { -1 }
        def perform = raise "boom"
      end

      ticket = TestTicketBadWaitOp.new.async.call
      error = assert_raises(ArgumentError) do
        Dex::Operation::TicketJob.perform_now(**job_arguments(enqueued_jobs.pop))
      end
      assert_match(/Proc returned -1 for attempt 1/, error.message)
      assert ticket.reload.failed?
      assert_equal "RuntimeError", ticket.record.error_code
      assert_empty enqueued_jobs
    end
  end

  def test_ticketed_business_error_is_recorded_and_discarded
    with_ticket_class do
      define_operation(:TestTicketBusinessErrorOp) do
        error :sold_out
        retries 2
        def perform = error!(:sold_out)
      end

      ticket = TestTicketBusinessErrorOp.new.async.call
      Dex::Operation::TicketJob.perform_now(**job_arguments(enqueued_jobs.pop))

      assert ticket.reload.error?
      assert_equal :sold_out, ticket.outcome.code
      assert_empty enqueued_jobs
    end
  end

  private

  def job_arguments(job)
    ActiveJob::Arguments.deserialize(job[:args]).first.transform_keys(&:to_sym)
  end

  def perform_direct(job)
    Dex::Operation::DirectJob.set(queue: job[:queue]).perform_now(**job_arguments(job))
  end

  def perform_direct_args(**arguments)
    Dex::Operation::DirectJob.perform_now(**arguments)
  end
end
