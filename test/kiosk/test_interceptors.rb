# frozen_string_literal: true

require "test_helper"

class TestKioskInterceptors < Minitest::Test
  def setup
    setup_test_database
  end

  def base_op
    @base_op ||= define_operation(:InterceptedOp) do
      authorize false
      prop? :note, String
      def perform = { "status" => "done" }
    end
  end

  def kiosk_with(op: base_op, &interceptor)
    build_kiosk do
      error :rate_limited, "Try again later"
      operation(op, as: "run", visible: true, params: :all, serialize: :value, errors: {})
      around_dispatch(&interceptor) if interceptor
    end
  end

  def test_pass_through
    kiosk = kiosk_with { |_dispatch, &execute| execute.call }

    result = kiosk.call("run", params: {})
    assert_instance_of Dex::Ok, result
    assert_equal({ "status" => "done" }, result.value)
  end

  def test_short_circuit_with_declared_kiosk_code
    kiosk = kiosk_with do |dispatch, &execute|
      next Dex::Err.new(Dex::Error.new(:rate_limited, "Try again later"), source: dispatch.source) \
        if dispatch.params[:note] == "limit-me"

      execute.call
    end

    limited = kiosk.call("run", params: { "note" => "limit-me" })
    assert_equal :rate_limited, limited.code

    passed = kiosk.call("run", params: {})
    assert_instance_of Dex::Ok, passed
  end

  def test_short_circuit_messages_and_details_are_scrubbed_to_the_declared_projection
    kiosk = kiosk_with do |_dispatch, &_execute|
      Dex::Err.new(Dex::Error.new(:rate_limited, "internal quota key: hunter2",
        details: { redis_url: "redis://secret" }))
    end

    result = kiosk.call("run", params: {})

    assert_equal :rate_limited, result.code
    assert_equal "Try again later", result.message
    assert_nil result.details
    refute_match(/hunter2|redis/, result.inspect)
  end

  def test_interceptor_ok_values_pass_output_protection
    unsafe = kiosk_with { |_dispatch, &_execute| Dex::Ok.new({ at: Time.now }) }
    assert_equal :dispatch_failed, unsafe.call("run", params: {}).code

    safe = kiosk_with { |_dispatch, &_execute| Dex::Ok.new({ cached: :yes }) }
    result = safe.call("run", params: {})
    assert_instance_of Dex::Ok, result
    assert_equal({ "cached" => "yes" }, result.value)
  end

  def test_interceptor_ok_must_match_returns_type
    op = base_op
    kiosk = build_kiosk do
      operation(op, as: "run", visible: true, params: :all, serialize: :value, errors: {},
        returns: Dex::Operation._Hash(String, String))
      around_dispatch { |_d, &_execute| Dex::Ok.new({ "count" => 42 }) }
    end

    assert_equal :dispatch_failed, kiosk.call("run", params: {}).code
  end

  def test_short_circuit_with_undeclared_code_is_dispatch_failed
    kiosk = kiosk_with do |_dispatch, &_execute|
      Dex::Err.new(Dex::Error.new(:sneaky_code, "nope"))
    end

    result = kiosk.call("run", params: {})
    assert_equal :dispatch_failed, result.code
  end

  def test_non_result_return_is_dispatch_failed
    kiosk = kiosk_with { |_dispatch, &_execute| "not a result" }

    assert_equal :dispatch_failed, kiosk.call("run", params: {}).code
  end

  def test_interceptor_exception_is_dispatch_failed_and_scrubbed
    kiosk = kiosk_with { |_dispatch, &_execute| raise "limiter store token hunter2" }

    result = kiosk.call("run", params: {})
    assert_equal :dispatch_failed, result.code
    refute_match(/hunter2/, result.inspect)
  end

  def test_interceptors_observe_prepared_ids_never_models
    seen = nil
    mine = TestModel.create!(name: "mine")
    bridge = Object.new
    def bridge.allowed?(_check) = true
    def bridge.scope(_request) = TestModel.all
    Dex.configure { |c| c.authorize_with = bridge }

    op = define_operation(:InterceptedRefOp) do
      authorize false
      prop :model, _Ref(TestModel, scope: :authorized, to: :show)
      def perform = model.name
    end
    kiosk = build_kiosk do
      operation(op, as: "run", visible: true, params: :all, serialize: :value, errors: {})
      around_dispatch do |dispatch, &execute|
        seen = dispatch.params
        execute.call
      end
    end

    result = kiosk.call("run", params: { "model" => mine.id })

    assert_instance_of Dex::Ok, result
    assert_equal mine.id, seen[:model]
    refute_kind_of TestModel, seen[:model]
    assert seen.frozen?
  ensure
    Dex.configure { |c| c.authorize_with = nil }
  end

  def test_continuation_is_single_use
    kiosk = kiosk_with do |_dispatch, &execute|
      execute.call
      execute.call
    end

    assert_equal :dispatch_failed, kiosk.call("run", params: {}).code
  end

  def test_continuation_expires_after_interceptor_returns
    captured = nil
    kiosk = kiosk_with do |_dispatch, &execute|
      captured = execute
      Dex::Err.new(Dex::Error.new(:rate_limited, "Try again later"))
    end

    kiosk.call("run", params: {})

    error = assert_raises(Dex::Authorize::EvaluationError) { captured.call }
    assert_match(/expired|already called/, error.message)
  end

  def test_continuation_bound_to_thread
    cross_thread_error = nil
    kiosk = kiosk_with do |_dispatch, &execute|
      Thread.new do
        execute.call
      rescue => e
        cross_thread_error = e
      end.join
      execute.call
    end

    result = kiosk.call("run", params: {})

    assert_instance_of Dex::Ok, result
    assert_kind_of Dex::Authorize::EvaluationError, cross_thread_error
    assert_match(/different thread or fiber/, cross_thread_error.message)
  end

  def test_continuation_bound_to_fiber
    fiber_error = nil
    kiosk = kiosk_with do |_dispatch, &execute|
      Fiber.new do
        execute.call
      rescue => e
        fiber_error = e
      end.resume
      execute.call
    end

    result = kiosk.call("run", params: {})

    assert_instance_of Dex::Ok, result
    assert_kind_of Dex::Authorize::EvaluationError, fiber_error
  end

  def test_interceptors_nest_parent_first_outermost
    order = []
    op = base_op
    parent = build_kiosk do
      operation(op, as: "run", visible: true, params: :all, serialize: :value, errors: {})
      around_dispatch do |_d, &execute|
        order << :parent_in
        result = execute.call
        order << :parent_out
        result
      end
    end
    child = Class.new(parent) do
      around_dispatch do |_d, &execute|
        order << :child_in
        result = execute.call
        order << :child_out
        result
      end
    end

    child.call("run", params: {})

    assert_equal %i[parent_in child_in child_out parent_out], order
  end

  def test_interceptor_runs_before_any_record_is_touched
    loads = 0
    bridge = Object.new
    def bridge.allowed?(_check) = true
    bridge.define_singleton_method(:scope) do |_request|
      loads += 1
      TestModel.all
    end
    Dex.configure { |c| c.authorize_with = bridge }

    mine = TestModel.create!(name: "mine")
    op = define_operation(:LazyRefOp) do
      authorize false
      prop :model, _Ref(TestModel, scope: :authorized, to: :show)
      def perform = model.name
    end
    kiosk = build_kiosk do
      operation(op, as: "run", visible: true, params: :all, serialize: :value, errors: {})
      around_dispatch do |_d, &_execute|
        Dex::Err.new(Dex::Error.new(:rate_limited, "Try again later"))
      end
      error :rate_limited, "Try again later"
    end

    result = kiosk.call("run", params: { "model" => mine.id })

    assert_equal :rate_limited, result.code
    assert_equal 0, loads
  ensure
    Dex.configure { |c| c.authorize_with = nil }
  end
end
