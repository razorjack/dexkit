# frozen_string_literal: true

require "test_helper"

class TestKioskDispatch < Minitest::Test
  class OwnerBridge
    def allowed?(check)
      check.principal.is_a?(Hash) && check.principal[:role] == "staff"
    end

    def scope(request)
      TestModel.where(name: request.principal&.dig(:owns))
    end
  end

  def setup
    setup_test_database
    Dex.configure { |c| c.authorize_with = OwnerBridge.new }
  end

  def staff
    { type: :user, id: 1, role: "staff", owns: "mine" }
  end

  def place_op
    define_operation(:KioskPlaceOp) do
      authorize false
      prop :quantity, Integer
      prop? :note, String
      error :out_of_stock, "Out of stock"
      error :flaky
      def perform
        error!(:out_of_stock, details: { available: 2, warehouse: "secret-1" }) if quantity > 2
        error!(:flaky, "runtime secret detail") if quantity.negative?
        { id: "ord_1", status: "placed", quantity: quantity }
      end
    end
  end

  def place_kiosk(**overrides)
    op = place_op
    options = {
      as: "place_order", visible: true, params: %i[quantity note],
      serialize: ->(r) { r.slice(:id, :status) },
      errors: { out_of_stock: "Out of stock" }
    }.merge(overrides)

    build_kiosk { operation(op, **options) }
  end

  # --- one return contract ---

  def test_success_is_projected_ok
    result = place_kiosk.call("place_order", params: { "quantity" => 1 })

    assert_instance_of Dex::Ok, result
    assert_equal({ "id" => "ord_1", "status" => "placed" }, result.value)
  end

  def test_unknown_invisible_and_visibility_failure_converge
    kiosk = place_op.then do |op|
      build_kiosk do
        operation(op, as: "hidden", visible: ->(p) { p&.dig(:role) == "staff" },
          params: :all, serialize: :value, errors: {})
        operation(op, as: "broken", visible: ->(_p) { raise "vis check exploded" },
          params: :all, serialize: :value, errors: {})
      end
    end

    unknown = kiosk.call("nope", params: {})
    invisible = kiosk.call("hidden", params: {})
    failure = kiosk.call("broken", params: {})

    [unknown, invisible, failure].each do |result|
      assert_instance_of Dex::Err, result
      assert_equal :unknown_item, result.code
    end
    # Identical scrubbing except the echoed name.
    assert_equal invisible.message.sub("hidden", "X"), failure.message.sub("broken", "X")
    refute_match(/exploded/, failure.message)

    Dex.with_actor(staff) do
      assert_instance_of Dex::Ok, kiosk.call("hidden", params: { "quantity" => 1 })
    end
  end

  # --- input scrubbing ---

  def test_unprojected_key_is_invalid_params
    result = place_kiosk.call("place_order", params: { "quantity" => 1, "hack" => "x" })

    assert_equal :invalid_params, result.code
    assert_match(/unknown key "hack"/, result.message)
  end

  def test_duplicate_string_symbol_keys_rejected
    result = place_kiosk.call("place_order", params: { "quantity" => 1, :quantity => 2 })

    assert_equal :invalid_params, result.code
  end

  def test_context_mapped_prop_injection_is_invalid_params
    op = define_operation(:ContextInjectionOp) do
      authorize false
      prop? :tenant_id, Integer
      context :tenant_id
      def perform = tenant_id
    end
    kiosk = build_kiosk do
      operation(op, as: "x", visible: true, params: :all, serialize: :value, errors: {})
    end

    result = kiosk.call("x", params: { "tenant_id" => 999 })

    assert_equal :invalid_params, result.code
  end

  def test_type_mismatch_never_echoes_the_value
    result = place_kiosk.call("place_order", params: { "quantity" => "top-secret" })

    assert_equal :invalid_params, result.code
    refute_match(/top-secret/, result.message)
  end

  # --- error projection ---

  def test_projected_error_uses_static_message_never_runtime_details
    result = place_kiosk.call("place_order", params: { "quantity" => 5 })

    assert_equal :out_of_stock, result.code
    assert_equal "Out of stock", result.message
    assert_nil result.details
    refute_match(/secret-1/, result.inspect)
  end

  def test_details_lambda_projects_allowed_fields_only
    kiosk = place_kiosk(errors: {
      out_of_stock: { message: "Out of stock", details: ->(d) { d.slice(:available) } }
    })

    result = kiosk.call("place_order", params: { "quantity" => 5 })

    assert_equal({ "available" => 2 }, result.details)
    refute_match(/warehouse/, result.inspect)
  end

  def test_unprojected_code_becomes_dispatch_failed
    result = place_kiosk.call("place_order", params: { "quantity" => -1 })

    assert_equal :dispatch_failed, result.code
    refute_match(/runtime secret detail/, result.inspect)
  end

  def test_raw_exception_scrubbed_to_dispatch_failed
    op = define_operation(:ExplodingOp) do
      authorize false
      def perform = raise("database password is hunter2")
    end
    kiosk = build_kiosk do
      operation(op, as: "x", visible: true, params: :all, serialize: :value, errors: {})
    end

    result = kiosk.call("x", params: {})

    assert_equal :dispatch_failed, result.code
    refute_match(/hunter2/, result.inspect)
  end

  # --- output projection ---

  def test_serializer_returning_unsafe_values_is_dispatch_failed
    op = define_operation(:UnsafeSerializerOp) do
      authorize false
      def perform = :done
    end
    kiosk = build_kiosk do
      operation(op, as: "x", visible: true, params: :all,
        serialize: ->(_) { { at: Time.now } }, errors: {})
    end

    result = kiosk.call("x", params: {})
    assert_equal :dispatch_failed, result.code
  end

  def test_returns_type_violation_is_dispatch_failed
    op = define_operation(:ReturnsTypeOp) do
      authorize false
      def perform = { "answer" => 42 }
    end

    strict = build_kiosk do
      operation(op, as: "x", visible: true, params: :all, serialize: :value, errors: {},
        returns: Dex::Operation._Hash(String, String))
    end
    loose = build_kiosk do
      operation(op, as: "x", visible: true, params: :all, serialize: :value, errors: {},
        returns: Dex::Operation._Hash(String, Integer))
    end

    assert_equal :dispatch_failed, strict.call("x", params: {}).code
    assert_instance_of Dex::Ok, loose.call("x", params: {})
  end

  # --- denial ---

  def test_denial_any_phase_is_err_not_authorized
    op = define_operation(:ProtectedKioskOp) do
      authorize to: :run
      def perform = :done
    end
    kiosk = build_kiosk do
      operation(op, as: "x", visible: true, params: :all, serialize: :value, errors: {})
    end

    result = kiosk.call("x", params: {})
    assert_equal :not_authorized, result.code

    Dex.with_actor(staff) do
      assert_instance_of Dex::Ok, kiosk.call("x", params: {})
    end
  end

  def test_unauthorized_and_nonexistent_refs_indistinguishable_through_dispatch
    mine = TestModel.create!(name: "mine")
    other = TestModel.create!(name: "other")
    op = define_operation(:ScopedDispatchOp) do
      authorize false
      prop :model, _Ref(TestModel, scope: :authorized, to: :show)
      def perform = model.name
    end
    kiosk = build_kiosk do
      operation(op, as: "x", visible: true, params: :all, serialize: :value, errors: {})
    end

    Dex.with_actor(staff) do
      ok = kiosk.call("x", params: { "model" => mine.id })
      assert_instance_of Dex::Ok, ok

      unauthorized = kiosk.call("x", params: { "model" => other.id })
      nonexistent = kiosk.call("x", params: { "model" => 999_999 })

      assert_equal :not_authorized, unauthorized.code
      assert_equal :not_authorized, nonexistent.code
      assert_equal unauthorized.message, nonexistent.message
    end
  end

  # --- instrumentation ---

  def test_dispatch_lifecycle_instrumentation
    events = []
    subscriber = Dex::Instrumentation.subscribe(
      :kiosk_dispatch_started, :kiosk_dispatch_finished
    ) { |name, payload| events << [name, payload] }

    Dex.with_actor(staff) do
      place_kiosk.call("place_order", params: { "quantity" => 1 })
    end

    started = events.find { |name, _| name == :kiosk_dispatch_started }[1]
    finished = events.find { |name, _| name == :kiosk_dispatch_finished }[1]

    assert_match(/\Adsp_/, started[:dispatch_id])
    assert_equal "place_order", started[:item]
    assert_equal({ type: "user", id: "1" }, started[:actor])
    assert_equal :ok, finished[:outcome]
    assert_kind_of Float, finished[:duration]
    refute_match(/owns/, events.inspect)
  ensure
    Dex::Instrumentation.unsubscribe(subscriber)
  end

  # --- explain item ---

  def test_explain_item_preflights_operations
    op = define_operation(:ExplainTargetOp) do
      authorize to: :run
      guard(:limited, "Limited") { false }
      def perform = :done
    end
    kiosk = build_kiosk do
      operation(op, as: "target", visible: true, params: :all, serialize: :value, errors: {})
      explain true
    end

    Dex.with_actor(staff) do
      result = kiosk.call("explain", params: { "name" => "target", "params" => {} })

      assert_instance_of Dex::Ok, result
      assert_equal "target", result.value["item"]
      assert result.value["authorized"]
      assert result.value["callable"]
      assert result.value["executable"]
      assert_equal [{ "name" => "limited", "passed" => true }], result.value["guards"]
    end

    denied = kiosk.call("explain", params: { "name" => "target", "params" => {} })
    refute denied.value["authorized"]
    refute denied.value["executable"]
  end

  def test_explain_is_not_an_oracle
    other = TestModel.create!(name: "other")
    op = define_operation(:ExplainScopedOp) do
      authorize false
      prop :model, _Ref(TestModel, scope: :authorized, to: :show)
      def perform = model.name
    end
    kiosk = build_kiosk do
      operation(op, as: "target", visible: true, params: :all, serialize: :value, errors: {})
      explain true
    end

    Dex.with_actor(staff) do
      unauthorized = kiosk.call("explain",
        params: { "name" => "target", "params" => { "model" => other.id } })
      nonexistent = kiosk.call("explain",
        params: { "name" => "target", "params" => { "model" => 999_999 } })

      assert_equal unauthorized.value, nonexistent.value
      refute unauthorized.value["executable"]
    end
  end

  def test_explain_reports_no_guard_state_after_a_denial
    record = TestModel.create!(name: "mine")
    guard_runs = 0
    op = define_operation(:ExplainRecordOp) do
      prop :model, _Ref(TestModel)
      authorize :model, to: :cancel
      guard(:already_cancelled, "Already cancelled") do
        guard_runs += 1
        true
      end
      def perform = :done
    end
    kiosk = build_kiosk do
      operation(op, as: "target", visible: true, params: :all, serialize: :value,
        errors: { already_cancelled: "Already cancelled" }, unscoped_refs: :allow)
      explain true
    end
    params = { "name" => "target", "params" => { "model" => record.id } }

    denied = Dex.with_actor({ type: :user, id: 2, role: "guest" }) do
      kiosk.call("explain", params: params)
    end

    assert_equal(
      { "item" => "target", "kind" => "operation", "authorized" => false,
        "callable" => false, "executable" => false, "guards" => [] },
      denied.value
    )
    assert_equal 0, guard_runs

    allowed = Dex.with_actor(staff) { kiosk.call("explain", params: params) }

    assert allowed.value["authorized"]
    refute allowed.value["executable"]
    assert_equal [{ "name" => "already_cancelled", "passed" => false }], allowed.value["guards"]
  end

  def test_explain_converges_unknown_and_invisible
    op = define_operation(:ExplainHiddenOp) do
      authorize false
      def perform = :done
    end
    kiosk = build_kiosk do
      operation(op, as: "hidden", visible: ->(_p) { false }, params: :all,
        serialize: :value, errors: {})
      explain true
    end

    unknown = kiosk.call("explain", params: { "name" => "ghost" })
    invisible = kiosk.call("explain", params: { "name" => "hidden" })

    assert_equal :unknown_item, unknown.code
    assert_equal :unknown_item, invisible.code
  end

  def test_missing_required_projected_param_is_invalid_params
    result = place_kiosk.call("place_order", params: { "note" => "gift" })

    assert_equal :invalid_params, result.code
    assert_match(/requires "quantity"/, result.message)
  end

  def test_argument_error_from_perform_stays_dispatch_failed
    op = define_operation(:KioskArgumentErrorOp) do
      authorize false
      prop :quantity, Integer
      def perform = raise(ArgumentError, "bug in perform")
    end
    kiosk = build_kiosk { operation(op, as: "broken", visible: true, params: :all, serialize: :value, errors: {}) }

    assert_equal :dispatch_failed, kiosk.call("broken", params: { "quantity" => 1 }).code
  end
end
