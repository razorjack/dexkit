# frozen_string_literal: true

require "test_helper"

class TestEventAsyncTransaction < Minitest::Test
  include ActiveJob::TestHelper

  def setup
    super
    setup_test_database
  end

  def test_enqueue_waits_for_transaction_commit
    define_event(:TxDeferEvent) { prop :n, Integer }
    define_handler(:TxDeferHandler) do
      on TxDeferEvent
      mode :async
      def perform = nil
    end

    ActiveRecord::Base.transaction do
      TxDeferEvent.publish(n: 1)
      assert_equal 0, enqueued_jobs.size, "must not enqueue before commit"
    end

    assert_equal 1, enqueued_jobs.size
  end

  def test_enqueue_dropped_on_rollback
    define_event(:TxRollbackEvent) { prop :n, Integer }
    define_handler(:TxRollbackHandler) do
      on TxRollbackEvent
      mode :async
      def perform = nil
    end

    ActiveRecord::Base.transaction do
      TxRollbackEvent.publish(n: 1)
      raise ActiveRecord::Rollback
    end

    assert_equal 0, enqueued_jobs.size
  end

  def test_enqueue_immediate_outside_transaction
    define_event(:TxImmediateEvent) { prop :n, Integer }
    define_handler(:TxImmediateHandler) do
      on TxImmediateEvent
      mode :async
      def perform = nil
    end

    TxImmediateEvent.publish(n: 1)
    assert_equal 1, enqueued_jobs.size
  end

  def test_enqueue_defers_inside_operation_transaction
    define_event(:TxOpEvent) { prop :n, Integer }
    define_handler(:TxOpHandler) do
      on TxOpEvent
      mode :async
      def perform = nil
    end

    pending_inside = nil
    op_class = define_operation(:TxOpPublish) do
      transaction true
      define_method(:perform) do
        TxOpEvent.publish(n: 1)
        pending_inside = ActiveJob::Base.queue_adapter.enqueued_jobs.size
      end
    end

    op_class.call!
    assert_equal 0, pending_inside, "enqueue must defer inside the operation transaction"
    assert_equal 1, enqueued_jobs.size
  end

  def test_enqueue_dropped_when_operation_rolls_back
    define_event(:TxOpFailEvent) { prop :n, Integer }
    define_handler(:TxOpFailHandler) do
      on TxOpFailEvent
      mode :async
      def perform = nil
    end

    op_class = define_operation(:TxOpFailPublish) do
      transaction true
      error :nope
      define_method(:perform) do
        TxOpFailEvent.publish(n: 1)
        error!(:nope)
      end
    end

    result = op_class.call
    assert_instance_of Dex::Err, result
    assert_equal 0, enqueued_jobs.size, "ghost job must not survive the rollback"
  end

  def test_inline_handlers_still_run_inside_transaction
    define_event(:TxInlineEvent) { prop :n, Integer }
    received = []
    define_handler(:TxInlineHandler) do
      on TxInlineEvent
      mode :inline
      define_method(:perform) { received << event.n }
    end

    ActiveRecord::Base.transaction do
      TxInlineEvent.publish(n: 1)
      assert_equal [1], received, "inline handlers share the publisher's transaction"
    end
  end
end
