# frozen_string_literal: true

require "test_helper"
require "dex/test_helpers"

class TestCombinedHelpers < Minitest::Test
  def setup
    super
    setup_test_database
    Dex.configuration.webhook_store = Dex::Webhook::Store::Memory.new
    @operation = build_operation { def perform = :operation }
    @func = Class.new(Dex::Func) { def perform = :func }
    @webhook = Class.new(Dex::Webhook) do
      source :acme
      verify { true }
      dedup false
      def perform = nil
    end
  end

  def test_testing_accepts_an_operation
    test = test_class { |c| c.testing @operation }.new("test")

    assert_equal :operation, test.call_operation!
  end

  def test_testing_accepts_a_func
    test = test_class { |c| c.testing @func }.new("test")

    assert_equal :func, test.call_func!
  end

  def test_testing_accepts_a_webhook
    test = test_class { |c| c.testing @webhook }.new("test")

    assert_predicate test.deliver_verified(payload: {}), :handled?
  end

  def test_each_kind_keeps_its_own_subject
    test = test_class { |c|
      c.testing @operation
      c.testing @func
    }.new("test")

    assert_equal :operation, test.call_operation!
    assert_equal :func, test.call_func!
  end

  def test_subclass_inherits_and_overrides_subjects
    other = build_operation { def perform = :other }
    parent = test_class { |c|
      c.testing @operation
      c.testing @func
    }
    child = Class.new(parent) { testing other }

    assert_equal :other, child.new("test").call_operation!
    assert_equal :func, child.new("test").call_func!
    assert_equal :operation, parent.new("test").call_operation!
  end

  def test_helpers_combine_in_any_order
    helpers = [Dex::Operation::TestHelpers, Dex::Func::TestHelpers, Dex::Webhook::TestHelpers]

    helpers.permutation.each do |order|
      klass = test_class(*order) { |c| c.testing @operation }
      assert_equal :operation, klass.new("test").call_operation!
    end
  end

  def test_helpers_added_by_a_subclass_extend_the_accepted_kinds
    child = Class.new(test_class(Dex::Operation::TestHelpers)) { include Dex::Func::TestHelpers }
    child.testing @operation
    child.testing @func

    assert_equal :operation, child.new("test").call_operation!
    assert_equal :func, child.new("test").call_func!
  end

  def test_rejects_other_classes_and_keeps_the_subject
    klass = test_class { |c| c.testing @operation }

    [String, nil, :order, Dex::Operation].each do |invalid|
      error = assert_raises(ArgumentError) { klass.testing invalid }
      assert_equal "testing expects a Dex::Operation, Dex::Func or Dex::Webhook subclass, got #{invalid.inspect}.",
        error.message
    end
    assert_equal :operation, klass.new("test").call_operation!
  end

  def test_rejects_kinds_whose_helpers_are_not_included
    klass = test_class(Dex::Operation::TestHelpers)

    error = assert_raises(ArgumentError) { klass.testing String }
    assert_equal "testing expects a Dex::Operation subclass, got String.", error.message
    assert_raises(ArgumentError) { klass.testing @func }
  end

  private

  # A plain superclass keeps these classes out of Minitest's runnables.
  def test_class(*helpers)
    helpers = [Dex::TestHelpers] if helpers.empty?
    base = Class.new do
      def initialize(name) = @name = name
    end
    Class.new(base) { helpers.each { |helper| include helper } }.tap { |klass| yield klass if block_given? }
  end
end
