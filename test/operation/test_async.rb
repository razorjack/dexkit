# frozen_string_literal: true

require "test_helper"

class TestOperationAsync < Minitest::Test
  include ActiveJob::TestHelper

  def setup
    setup_test_database
  end

  def test_async_returns_proxy
    op = build_async_operation.new(name: "Test")
    proxy = op.async

    assert_instance_of Dex::Operation::AsyncProxy, proxy
  end

  def test_async_perform_enqueues_job
    op = build_async_operation.new(name: "Test")

    assert_enqueued_with(job: Dex::Operation::DirectJob) do
      op.async.call
    end
  end

  def test_job_executes_operation
    spy = Minitest::Mock.new
    spy.expect :call, nil, ["Test"]

    operation(name: :TestSpyOperation, params: { name: String, spy: Object }) do
      spy.call(name)
    end

    # Directly test the job execution (avoids Rails 8 tagged_logger issues)
    Dex::Operation::DirectJob.new.perform(class_name: "TestSpyOperation", params: { name: "Test", spy: spy })

    assert_mock spy
  end

  def test_job_rejects_a_class_that_is_not_an_operation
    [Kernel, Object, Dex::Operation, Dex::Func].each do |constant|
      error = assert_raises(ArgumentError) do
        Dex::Operation::DirectJob.new.perform(class_name: constant.name, params: {})
      end
      assert_equal "#{constant.name} is not a Dex::Operation subclass. Async jobs run only operations, " \
        "so check the job's class_name argument.", error.message
    end
    assert_empty enqueued_jobs
  end

  def test_reused_proxy_enqueues_current_prop_values
    op = build_async_operation { prop :count, Integer, writer: :public }.new(name: "Test", count: 1)
    proxy = op.async

    proxy.call
    op.count = 2
    proxy.call

    counts = enqueued_jobs.map { |job| job[:args].first["params"]["count"] }
    assert_equal [1, 2], counts
  end

  def test_async_with_queue
    op = build_async_operation.new(name: "Test")

    assert_enqueued_with(job: Dex::Operation::DirectJob, queue: "low") do
      op.async(queue: "low").call
    end
  end

  def test_async_with_delay
    freeze_time = Time.now
    Time.stub :now, freeze_time do
      op = build_async_operation.new(name: "Test")

      assert_enqueued_with(job: Dex::Operation::DirectJob) do
        op.async(in: 300).call # 5 minutes in seconds
      end
    end
  end

  def test_async_with_scheduled_time
    scheduled_time = Time.now + 3600 # 1 hour from now
    op = build_async_operation.new(name: "Test")

    assert_enqueued_with(job: Dex::Operation::DirectJob, at: scheduled_time) do
      op.async(at: scheduled_time).call
    end
  end

  def test_class_level_async_sets_defaults
    op_class = build_async_operation do
      async queue: "background"
    end

    assert_enqueued_with(job: Dex::Operation::DirectJob, queue: "background") do
      op_class.new(name: "Test").async.call
    end
  end

  def test_runtime_options_override_class_defaults
    op_class = build_async_operation do
      async queue: "low"
    end

    assert_enqueued_with(job: Dex::Operation::DirectJob, queue: "urgent") do
      op_class.new(name: "Test").async(queue: "urgent").call
    end
  end

  def test_set_async_equivalent_to_shortcut
    op1 = build_async_operation do
      async queue: "low"
    end

    op2 = build_async_operation do
      set :async, queue: "low"
    end

    assert_equal op1.settings_for(:async), op2.settings_for(:async)
  end

  def test_async_with_queue_and_scheduled_time
    scheduled_time = Time.now + 3600
    op = build_async_operation.new(name: "Test")

    assert_enqueued_with(job: Dex::Operation::DirectJob, queue: "low", at: scheduled_time) do
      op.async(queue: "low", at: scheduled_time).call
    end
  end

  def test_async_with_queue_and_delay
    op = build_async_operation.new(name: "Test")

    assert_enqueued_with(job: Dex::Operation::DirectJob, queue: "low") do
      op.async(queue: "low", in: 300).call
    end
  end

  def test_class_defaults_compose_with_runtime_options
    scheduled_time = Time.now + 3600

    op_class = build_async_operation do
      async queue: "low"
    end

    assert_enqueued_with(job: Dex::Operation::DirectJob, queue: "low", at: scheduled_time) do
      op_class.new(name: "Test").async(at: scheduled_time).call
    end
  end

  def test_async_rejects_anonymous_operation_class
    op = build_operation do
      prop :name, String
      def perform = name
    end

    err = assert_raises(ArgumentError) { op.new(name: "Test").async.call }
    assert_match(/anonymous operation class/, err.message)
    assert_match(/Assign the class to a constant/, err.message)
  end

  def test_async_dsl_rejects_in_and_at_together
    err = assert_raises(ArgumentError) do
      build_async_operation do
        async in: 300, at: Time.now + 3600
      end
    end
    assert_match(/both in: and at:/, err.message)
  end

  def test_async_dsl_rejects_in_and_at_across_declarations
    err = assert_raises(ArgumentError) do
      build_async_operation do
        async in: 300
        async at: Time.now + 3600
      end
    end
    assert_match(/merge across async declarations/, err.message)
  end

  def test_async_child_at_conflicts_with_parent_in
    parent = build_async_operation do
      async in: 300
    end

    err = assert_raises(ArgumentError) do
      Class.new(parent) { async at: Time.now + 3600 }
    end
    assert_match(/both in: and at:/, err.message)
  end

  def test_async_child_can_clear_inherited_in_with_nil
    parent = build_async_operation do
      async in: 300
    end

    at = Time.now + 3600
    child = Class.new(parent) { async in: nil, at: at }
    assert_equal at, child.settings_for(:async)[:at]
    assert_nil child.settings_for(:async)[:in]
  end

  def test_async_runtime_rejects_in_and_at_together
    op = build_async_operation.new(name: "Test")

    err = assert_raises(ArgumentError) { op.async(in: 300, at: Time.now + 3600) }
    assert_match(/in: or at:, not both/, err.message)
  end

  def test_async_rejects_in_and_at_across_class_and_runtime
    op_class = build_async_operation do
      async in: 300
    end

    err = assert_raises(ArgumentError) do
      op_class.new(name: "Test").async(at: Time.now + 3600).call
    end
    assert_match(/schedule conflict/, err.message)
    assert_match(/both in: and at: are set/, err.message)
  end

  def test_settings_inheritance_for_async
    parent = build_async_operation do
      set :async, queue: "default", priority: 5
    end

    child = build_async_operation(parent: parent) do
      set :async, priority: 10
    end

    assert_equal({ queue: "default", priority: 10 }, child.settings_for(:async))
  end

  # --- Round-trip serialization tests ---

  def test_async_round_trip_type_coercion
    # Date
    define_operation(:TestDateOp) do
      prop :due, Date
      def perform = due
    end
    date_result = Dex::Operation::DirectJob.new.perform(
      class_name: "TestDateOp", params: { "due" => "2025-06-15" }
    )
    assert_equal Date.new(2025, 6, 15), date_result

    # Time
    define_operation(:TestTimeOp) do
      prop :at, Time
      def perform = at
    end
    time_result = Dex::Operation::DirectJob.new.perform(
      class_name: "TestTimeOp", params: { "at" => "2025-06-15 10:30:00 UTC" }
    )
    assert_instance_of Time, time_result
    assert_equal 2025, time_result.year
    assert_equal 6, time_result.month
    assert_equal 15, time_result.day

    # Symbol
    define_operation(:TestSymbolOp) do
      prop :status, Symbol
      def perform = status
    end
    symbol_result = Dex::Operation::DirectJob.new.perform(
      class_name: "TestSymbolOp", params: { "status" => "active" }
    )
    assert_equal :active, symbol_result

    # Array of dates
    define_operation(:TestArrayDatesOp) do
      prop :dates, _Array(Date)
      def perform = dates
    end
    array_result = Dex::Operation::DirectJob.new.perform(
      class_name: "TestArrayDatesOp", params: { "dates" => ["2025-01-01", "2025-12-31"] }
    )
    assert_equal [Date.new(2025, 1, 1), Date.new(2025, 12, 31)], array_result

    # Record (_Ref)
    model = TestModel.create!(name: "Alice")
    define_operation(:TestRecordOp) do
      prop :model, _Ref(TestModel)
      def perform = model
    end
    record_result = Dex::Operation::DirectJob.new.perform(
      class_name: "TestRecordOp", params: { "model" => model.id }
    )
    assert_equal model, record_result
  end

  def test_async_round_trip_optional_date
    # Nil
    define_operation(:TestOptDateNilOp) do
      prop? :due, Date
      def perform = due
    end
    nil_result = Dex::Operation::DirectJob.new.perform(
      class_name: "TestOptDateNilOp", params: { "due" => nil }
    )
    assert_nil nil_result

    # Present
    define_operation(:TestOptDateOp) do
      prop? :due, Date
      def perform = due
    end
    present_result = Dex::Operation::DirectJob.new.perform(
      class_name: "TestOptDateOp", params: { "due" => "2025-06-15" }
    )
    assert_equal Date.new(2025, 6, 15), present_result
  end

  def test_async_job_restores_trace_context
    seen = nil

    define_operation(:AsyncTraceChild) do
      prop :name, String

      define_method(:perform) do
        seen = {
          trace_id: Dex::Trace.trace_id,
          actor: Dex::Trace.current_actor,
          classes: Dex::Trace.current.select { |f| f.type == :operation }.map(&:class_name)
        }
      end
    end

    define_operation(:AsyncTraceParent) do
      prop :name, String

      def perform
        AsyncTraceChild.new(name: name).async.call
      end
    end

    perform_enqueued_jobs do
      Dex.with_actor({ type: :user, id: 7 }) do
        Dex::Trace.start do
          AsyncTraceParent.new(name: "Ada").call!
        end
      end
    end

    assert_match(/\Atr_[1-9A-HJ-NP-Za-km-z]{20}\z/, seen[:trace_id])
    assert_equal "user", seen[:actor].actor_type
    assert_equal "7", seen[:actor].id
    assert_equal %w[AsyncTraceParent AsyncTraceChild], seen[:classes]
  end

  def test_async_serializes_with_as_json
    model = TestModel.create!(name: "Bob")

    define_operation(:TestSerializeOp) do
      prop :model, _Ref(TestModel)
      prop :due, Date
      def perform = nil
    end

    op = TestSerializeOp.new(model: model, due: Date.new(2025, 6, 15))
    proxy = op.async

    serialized = proxy.send(:serialized_params)

    assert_equal model.id, serialized["model"]
    assert_equal "2025-06-15", serialized["due"]
  end

  def test_async_raises_for_non_serializable_params
    non_serializable_class = Class.new do
      def as_json(*) = self
    end

    define_operation(:TestNonSerOp) do
      prop :data, Object
      def perform = nil
    end

    op = TestNonSerOp.new(data: non_serializable_class.new)

    error = assert_raises(ArgumentError) { op.async.call }
    assert_match(/TestNonSerOp cannot be enqueued: prop :data \(Object\) holds a value JSON cannot carry at \$\.data:/, error.message)
  end

  def test_async_rejects_objects_in_an_untyped_array
    item = Struct.new(:name)
    define_operation(:TestBareArrayOp) do
      prop :items, Array
      def perform = nil
    end

    error = assert_raises(ArgumentError) { TestBareArrayOp.new(items: ["ok", item.new("a")]).async.call }
    assert_match(/prop :items \(Array\) holds a value JSON cannot carry at \$\.items\[1\]:/, error.message)
    assert_empty enqueued_jobs
  end

  def test_async_rejects_symbols_in_a_hash
    define_operation(:TestSymbolHashOp) do
      prop :options, Hash
      prop :modes, _Hash(String, Symbol)
      def perform = nil
    end

    error = assert_raises(ArgumentError) { TestSymbolHashOp.new(options: { mode: "fast" }, modes: {}).async.call }
    assert_match(/prop :options \(Hash\) holds Symbols at \$\.options, which come back from JSON as Strings/, error.message)

    error = assert_raises(ArgumentError) { TestSymbolHashOp.new(options: {}, modes: { "a" => :fast }).async.call }
    assert_match(/prop :modes .* holds Symbols at \$\.modes/, error.message)
  end

  def test_async_rejects_a_date_inside_a_hash
    define_operation(:TestDateHashOp) do
      prop :options, Hash
      def perform = nil
    end

    error = assert_raises(ArgumentError) { TestDateHashOp.new(options: { "on" => Date.new(2026, 1, 1) }).async.call }
    assert_match(/holds a value JSON cannot carry at \$\.options\.on: Date values are not allowed/, error.message)
  end

  def test_async_rejects_a_symbol_in_a_union
    define_operation(:TestSymbolUnionOp) do
      prop :mode, _Union(Symbol, String)
      def perform = mode
    end

    assert_raises(ArgumentError) { TestSymbolUnionOp.new(mode: :fast).async.call }
    TestSymbolUnionOp.new(mode: "fast").async.call
    assert_equal 1, enqueued_jobs.size
  end

  def test_async_round_trips_json_data_and_coerced_types
    performed = []
    op_class = define_operation(:TestRoundTripTypesOp) do
      prop :items, Array
      prop :options, Hash
      prop :modes, _Array(Symbol)
      prop :due, _Nilable(_Array(Date))
      prop :count, _Integer(1..)
      prop :choice, _Union(String, Integer)
      prop :flag, _Boolean
    end
    op_class.define_method(:perform) { performed << [items, options, modes, due, count, choice, flag] }

    perform_enqueued_jobs do
      op_class.new(items: ["a", 1, { "b" => [nil, 2.5] }], options: { "nested" => { "on" => true } },
        modes: %i[fast slow], due: [Date.new(2026, 1, 1)], count: 3, choice: 7, flag: false).async.call
      op_class.new(items: [], options: {}, modes: [], due: nil, count: 1, choice: "x", flag: true).async.call
    end

    assert_equal [
      [["a", 1, { "b" => [nil, 2.5] }], { "nested" => { "on" => true } }, %i[fast slow], [Date.new(2026, 1, 1)], 3, 7, false],
      [[], {}, [], nil, 1, "x", true]
    ], performed
  end

  def test_async_keeps_full_time_precision_and_non_finite_decimals
    performed = []
    op_class = define_operation(:TestPreciseScalarsOp) do
      prop :at, Time
      prop :amount, BigDecimal
    end
    op_class.define_method(:perform) { performed << [at, amount] }
    at = Time.at(1_700_000_000, 123_456_789, :nsec)

    perform_enqueued_jobs { op_class.new(at: at, amount: BigDecimal("Infinity")).async.call }

    assert_equal [[at, BigDecimal("Infinity")]], performed
  end

  def test_async_rejects_a_date_time_in_a_date_prop
    define_operation(:TestDateTimeAsDateOp) do
      prop :on, Date
      def perform = nil
    end

    error = assert_raises(ArgumentError) { TestDateTimeAsDateOp.new(on: DateTime.new(2026, 1, 1, 10)).async.call }
    assert_match(/holds a DateTime at \$\.on that JSON cannot carry exactly/, error.message)
    TestDateTimeAsDateOp.new(on: Date.new(2026, 1, 1)).async.call
  end

  def test_async_rejects_an_unsaved_ref
    define_operation(:TestUnsavedRefOp) do
      prop :models, _Array(_Ref(TestModel))
      def perform = nil
    end

    saved = TestModel.create!(name: "saved")
    error = assert_raises(ArgumentError) do
      TestUnsavedRefOp.new(models: [saved, TestModel.new(name: "new")]).async.call
    end
    assert_match(/holds a record without an ID at \$\.models\[1\]/, error.message)
  end

  def test_async_rejects_a_coercion_block_that_changes_the_rebuilt_value
    define_operation(:TestCentsOp) do
      prop(:cents, Integer) { |value| value * 100 }
      prop(:email, String) { |value| value.strip.downcase }
      def perform = nil
    end

    error = assert_raises(ArgumentError) { TestCentsOp.new(cents: 5, email: "a@b.c").async.call }
    assert_match(/prop :cents .* has a coercion block that changes the value rebuilt at \$\.cents/, error.message)
  end

  def test_async_accepts_an_idempotent_coercion_block
    performed = []
    op_class = define_operation(:TestDowncaseOp) do
      prop(:email, String) { |value| value.strip.downcase }
    end
    op_class.define_method(:perform) { performed << email }

    perform_enqueued_jobs { op_class.new(email: " A@B.C ").async.call }
    assert_equal ["a@b.c"], performed
  end

  def test_async_rejects_a_coercion_block_that_cannot_take_its_output
    define_operation(:TestParseDateOp) do
      prop(:on, Date) { |value| Date.strptime(value, "%m/%d/%Y") }
      def perform = nil
    end

    error = assert_raises(ArgumentError) { TestParseDateOp.new(on: "03/09/2026").async.call }
    assert_match(/has a coercion block that fails on the value rebuilt at \$\.on/, error.message)
  end

  def test_async_raises_for_meta_the_queue_cannot_carry
    define_operation(:TestMetaKeyOp) { def perform = nil }

    error = assert_raises(ArgumentError) { TestMetaKeyOp.new.meta(tags: { 1 => "x" }).async.call }
    assert_match(/async meta must be JSON-serializable/, error.message)
    assert_match(/Hash key 1 \(Integer\)/, error.message)
  end

  def test_async_full_round_trip
    performed = []

    op_class = define_operation(:TestFullRoundTripOp) do
      prop :due, Date
      prop :label, String
    end

    op_class.define_method(:perform) do
      performed << { due: due, label: label }
    end

    op = op_class.new(due: Date.new(2025, 6, 15), label: "test")

    perform_enqueued_jobs do
      op.async.call
    end

    assert_equal [{ due: Date.new(2025, 6, 15), label: "test" }], performed
  end

  def test_direct_call_validates_types
    define_operation(:TestStrictOp) do
      prop :due, Date
      def perform = due
    end

    assert_raises(Literal::TypeError) do
      TestStrictOp.new(due: "2025-06-15").call!
    end
  end

  def test_operation_enqueued_notification_direct
    events = []
    Dex::Instrumentation.subscribe(:operation_enqueued) { |_, payload| events << payload }

    op = build_async_operation.new(name: "Test")
    op.async(queue: "low").call

    assert_equal 1, events.size
    payload = events.first
    assert_equal op.class, payload[:class]
    assert_nil payload[:execution_id]
    refute payload[:ticketed]
    assert_equal "low", payload[:queue]
  ensure
    Dex::Instrumentation.clear!
  end

  def test_operation_enqueued_notification_ticketed
    events = []
    Dex::Instrumentation.subscribe(:operation_enqueued) { |_, payload| events << payload }

    with_ticket_class do
      op = build_async_operation.new(name: "Test")
      op.async.call
    end

    assert_equal 1, events.size
    payload = events.first
    assert payload[:ticketed]
    assert_match(/\Aop_/, payload[:execution_id])
  ensure
    Dex::Instrumentation.clear!
  end

  def test_raising_enqueued_subscriber_keeps_the_queued_ticket
    Dex::Instrumentation.subscribe(:operation_enqueued) { raise "subscriber failed" }

    with_ticket_class do
      assert_raises(RuntimeError) { build_async_operation.new(name: "Test").async.call }
    end

    assert_equal 1, enqueued_jobs.size
    assert_equal 1, TicketRecord.count
  ensure
    Dex::Instrumentation.clear!
  end

  def test_rejected_enqueue_raises_without_notifying
    events = []
    Dex::Instrumentation.subscribe(:operation_enqueued) { |_, payload| events << payload }
    op = build_async_operation.new(name: "Test")

    Dex::Operation::DirectJob.stub(:perform_later, false) do
      error = assert_raises(ActiveJob::EnqueueError) { op.async.call }
      assert_match(/#{op.class.name} was not enqueued/, error.message)
    end
    assert_empty events
  ensure
    Dex::Instrumentation.clear!
  end

  def test_rejected_ticketed_enqueue_discards_the_ticket_record
    with_ticket_class do
      Dex::Operation::TicketJob.stub(:perform_later, false) do
        assert_raises(ActiveJob::EnqueueError) { build_async_operation.new(name: "Test").async.call }
      end
    end

    assert_equal 0, TicketRecord.count
  end

  private

  # Async operations need named classes (the job payload references the
  # operation by class name), so each build gets a unique tracked constant.
  def build_async_operation(parent: Dex::Operation, &block)
    @_async_op_counter = (@_async_op_counter || 0) + 1
    define_operation(:"AsyncTestOp#{@_async_op_counter}", parent: parent) do
      prop :name, String

      class_eval(&block) if block

      unless method_defined?(:perform, false)
        def perform
        end
      end
    end
  end
end
