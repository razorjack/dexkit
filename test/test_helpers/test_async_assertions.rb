# frozen_string_literal: true

require "test_helper"
require "dex/operation/test_helpers"

class TestAsyncAssertions < Minitest::Test
  include Dex::Operation::TestHelpers
  include ActiveJob::TestHelper
  include OperationHelpers

  def setup
    super
    setup_test_database
  end

  def test_assert_enqueues_operation
    op = define_operation(:AsyncTestOp) do
      prop :name, String
      def perform = name
    end

    assert_enqueues_operation(op) do
      op.new(name: "Alice").async.call
    end
  end

  def test_assert_enqueues_operation_fails_for_different_operation
    op = define_operation(:AsyncWantedOp) do
      prop :name, String
      def perform = name
    end
    other = define_operation(:AsyncOtherOp) do
      prop :name, String
      def perform = name
    end

    err = assert_raises(Minitest::Assertion) do
      assert_enqueues_operation(op) do
        other.new(name: "Alice").async.call
      end
    end
    assert_match(/Expected AsyncWantedOp to be enqueued/, err.message)
    assert_match(/enqueued operations were: \["AsyncOtherOp"\]/, err.message)
  end

  def test_assert_enqueues_operation_matches_among_several
    op = define_operation(:AsyncWantedOp2) do
      prop :name, String
      def perform = name
    end
    other = define_operation(:AsyncOtherOp2) do
      prop :name, String
      def perform = name
    end

    assert_enqueues_operation(op) do
      other.new(name: "Alice").async.call
      op.new(name: "Bob").async.call
    end
  end

  def test_assert_enqueues_operation_wraps_arbitrary_code
    op = define_operation(:AsyncTestOp3) do
      prop :name, String
      def perform = name
    end

    trigger = -> { op.new(name: "Bob").async.call }

    assert_enqueues_operation(op) do
      trigger.call
    end
  end

  def test_assert_enqueues_operation_fails_when_no_job
    op = define_operation(:AsyncTestOp4) do
      prop :name, String
      def perform = name
    end

    err = assert_raises(Minitest::Assertion) do
      assert_enqueues_operation(op) { "nothing" }
    end
    assert_match(/to be enqueued/, err.message)
  end

  def test_refute_enqueues_operation
    refute_enqueues_operation { "nothing happens" }

    op = define_operation(:AsyncTestOp2) do
      prop :name, String
      def perform = name
    end

    assert_raises(Minitest::Assertion) do
      refute_enqueues_operation do
        op.new(name: "Alice").async.call
      end
    end
  end

  def test_assert_enqueues_operation_with_ticket_class
    op = define_operation(:AsyncRecordOp) do
      prop :name, String
      def perform = name
    end

    with_ticket_class do
      assert_enqueues_operation(op) do
        op.new(name: "Alice").async.call
      end
    end
  end
end
