# frozen_string_literal: true

require "test_helper"
require "dex/operation/test_helpers"

class TestStubbing < Minitest::Test
  include Dex::Operation::TestHelpers
  include OperationHelpers

  def setup
    super
    setup_test_database
  end

  def test_stub_operation_with_return_value
    op = build_operation { def perform = "real" }

    stub_operation(op, returns: "fake") do
      assert_equal "fake", op.new.call!
    end

    assert_equal "real", op.new.call!
  end

  def test_stub_operation_with_nil_return
    op = build_operation { def perform = "real" }

    stub_operation(op, returns: nil) do
      assert_nil op.new.call!
    end
  end

  def test_nested_stub_restores_outer_stub
    op = build_operation { def perform = "real" }

    stub_operation(op, returns: "outer") do
      assert_equal "outer", op.new.call!

      stub_operation(op, returns: "inner") do
        assert_equal "inner", op.new.call!
      end

      # After the nested stub exits, the outer stub is restored
      assert_equal "outer", op.new.call!
    end

    # After both exit, the real operation runs
    assert_equal "real", op.new.call!
  end

  def test_stub_applies_to_async_workers
    operation(name: :StubbedAsyncOperation) { "real" }

    stub_operation(StubbedAsyncOperation, returns: "fake") do
      assert_equal "fake", Dex::Operation::DirectJob.new.perform(class_name: "StubbedAsyncOperation", params: {})
    end
  end

  def test_rejected_nested_stub_keeps_the_outer_stub
    op = build_operation { def perform = "real" }

    stub_operation(op, returns: "outer") do
      assert_raises(ArgumentError) { stub_operation(op, returns: "inner", error: :boom) { nil } }
      assert_equal "outer", op.new.call!
    end
  end

  def test_stub_operation_with_error_symbol
    op = build_operation { def perform = "real" }

    stub_operation(op, error: :fake_error) do
      err = assert_raises(Dex::Error) { op.new.call! }
      assert_equal :fake_error, err.code
    end
  end

  def test_stub_operation_rejects_returns_and_error_together
    op = build_operation { def perform = "real" }

    err = assert_raises(ArgumentError) do
      stub_operation(op, returns: "fake", error: :boom) { nil }
    end
    assert_match(/returns: or error:, not both/, err.message)
  end

  def test_stub_operation_with_error_hash
    op = build_operation { def perform = "real" }

    stub_operation(op, error: { code: :fail, message: "custom msg" }) do
      err = assert_raises(Dex::Error) { op.new.call! }
      assert_equal :fail, err.code
      assert_equal "custom msg", err.message
    end
  end

  def test_stub_clears_after_block
    op = build_operation { def perform = "real" }

    stub_operation(op, returns: "fake") do
      assert_equal "fake", op.new.call!
    end

    assert_equal "real", op.new.call!
  end

  def test_stub_clears_on_exception
    op = build_operation { def perform = "real" }

    begin
      stub_operation(op, returns: "fake") do
        raise "boom"
      end
    rescue RuntimeError
      nil
    end

    assert_equal "real", op.new.call!
  end

  def test_stub_works_with_safe
    op = build_operation { def perform = "real" }

    stub_operation(op, error: :stubbed) do
      result = op.new.call
      assert result.error?
      assert_equal :stubbed, result.code
    end
  end

  def test_stub_bypasses_perform
    performed = false
    op = build_operation do
      define_method(:perform) {
        performed = true
        "real"
      }
    end

    stub_operation(op, returns: "fake") do
      op.new.call!
    end

    refute performed
  end

  def test_stub_records_to_test_log
    op = build_operation { def perform = "real" }
    Dex::TestLog.clear!

    stub_operation(op, returns: "fake") do
      op.new.call!
    end

    refute Dex::TestLog.empty?
    entry = Dex::TestLog.calls.last
    assert_equal op, entry.operation_class
    assert entry.result.ok?
    assert_equal "fake", entry.result.value
  end

  def test_stub_requires_block
    op = build_operation { def perform = "real" }
    assert_raises(ArgumentError) { stub_operation(op, returns: "fake") }
  end
end
