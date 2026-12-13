# frozen_string_literal: true

require "test_helper"

class TestOperationContract < Minitest::Test
  def test_full_contract
    op = operation(
      params: { email: String, name: String },
      success: String,
      errors: %i[email_taken invalid_email]
    )

    c = op.contract
    assert_equal %i[email name], c.params.keys
    assert_equal String, c.success
    assert_equal %i[email_taken invalid_email], c.errors
  end

  def test_empty_operation_returns_defaults
    op = build_operation

    c = op.contract
    assert_equal({}, c.params)
    assert_nil c.success
    assert_equal [], c.errors
  end

  def test_params_only
    op = operation(params: { age: Integer })

    c = op.contract
    assert_equal [:age], c.params.keys
    assert_nil c.success
    assert_equal [], c.errors
  end

  def test_success_only
    op = operation(success: Integer)

    c = op.contract
    assert_equal({}, c.params)
    assert_equal Integer, c.success
    assert_equal [], c.errors
  end

  def test_errors_only
    op = operation(errors: %i[not_found forbidden])

    c = op.contract
    assert_equal({}, c.params)
    assert_nil c.success
    assert_equal %i[not_found forbidden], c.errors
  end

  def test_params_types_support_case_equality
    op = operation(params: { count: Integer })

    type = op.contract.params[:count]
    assert type === 42, "expected type to match via ===" # rubocop:disable Style/CaseEquality
  end

  def test_inheritance_child_inherits_parent_contract
    parent = operation(
      params: { name: String },
      success: String,
      errors: [:not_found]
    )
    child = build_operation(parent: parent)

    c = child.contract
    assert_equal [:name], c.params.keys
    assert_equal String, c.success
    assert_equal [:not_found], c.errors
  end

  def test_inheritance_child_merges_errors
    parent = operation(errors: [:not_found])
    child = build_operation(parent: parent) do
      error :forbidden
    end

    assert_equal %i[not_found forbidden], child.contract.errors
  end

  def test_contract_is_frozen
    op = build_operation
    assert op.contract.frozen?
  end

  def test_pattern_matching
    op = operation(
      params: { id: Integer },
      success: Integer,
      errors: [:missing]
    )

    op.contract => { params:, success:, errors: }

    assert_equal [:id], params.keys
    assert_equal Integer, success
    assert_equal [:missing], errors
  end

  def test_to_h
    op = operation(success: String, errors: [:fail])

    h = op.contract.to_h
    assert_instance_of Hash, h
    assert_equal "String", h[:success]
    assert_equal [:fail], h[:errors]
    assert h.key?(:params)
  end

  def test_to_h_without_source
    c = Dex::Operation::Contract.new(params: {}, success: nil, errors: [], guards: [])
    h = c.to_h
    assert_instance_of Hash, h
    assert_nil h[:success]
    assert_equal [], h[:errors]
  end

  def test_to_json_schema_without_source_raises
    c = Dex::Operation::Contract.new(params: {}, success: nil, errors: [], guards: [])
    assert_raises(ArgumentError) { c.to_json_schema }
  end

  def test_source_class_accessible
    op = build_operation { def perform = "ok" }
    c = op.contract
    assert_equal op, c.source_class
  end

  def test_source_class_nil_without_source
    c = Dex::Operation::Contract.new(params: {}, success: nil, errors: [], guards: [])
    assert_nil c.source_class
  end

  # --- error_definitions: the complete public error catalog ---

  def test_error_definitions_for_declared_codes
    op = build_operation do
      error :not_found, "Record not found"
      error :conflict
    end

    defs = op.contract.error_definitions
    assert_equal(
      { code: :not_found, message: "Record not found", sources: [:declared], ambiguous: false },
      defs.find { |d| d[:code] == :not_found }
    )
    assert_equal(
      { code: :conflict, message: nil, sources: [:declared], ambiguous: false },
      defs.find { |d| d[:code] == :conflict }
    )
  end

  def test_error_definitions_for_guard_codes
    op = build_operation do
      guard(:out_of_stock, "Out of stock") { false }
    end

    defs = op.contract.error_definitions
    assert_equal(
      { code: :out_of_stock, message: "Out of stock", sources: [:guard], ambiguous: false },
      defs.first
    )
  end

  def test_error_definitions_merges_declared_and_guard_sources
    op = build_operation do
      error :out_of_stock, "Out of stock"
      guard(:out_of_stock, "Product must be in stock") { false }
    end

    defn = op.contract.error_definitions.find { |d| d[:code] == :out_of_stock }
    assert_equal %i[declared guard], defn[:sources]
    # The explicit `error` declaration wins over the guard's message.
    assert_equal "Out of stock", defn[:message]
    refute defn[:ambiguous]
  end

  def test_error_definitions_includes_rescue_codes
    op = build_operation do
      rescue_from KeyError, as: :missing_key, message: "Key missing"
    end

    defn = op.contract.error_definitions.find { |d| d[:code] == :missing_key }
    assert_equal(
      { code: :missing_key, message: "Key missing", sources: [:rescue], ambiguous: false },
      defn
    )
  end

  def test_error_definitions_flags_conflicting_static_messages_as_ambiguous
    op = build_operation do
      guard(:busy, "System is busy") { false }
      rescue_from IOError, as: :busy, message: "Try again later"
    end

    defn = op.contract.error_definitions.find { |d| d[:code] == :busy }
    assert defn[:ambiguous]
    assert_nil defn[:message]
    assert_equal %i[guard rescue], defn[:sources]
  end

  def test_error_definitions_nearest_declared_message_wins_across_inheritance
    parent = build_operation do
      error :denied, "Parent message"
    end
    child = Class.new(parent) do
      error :denied, "Child message"
    end

    defn = child.contract.error_definitions.find { |d| d[:code] == :denied }
    assert_equal "Child message", defn[:message]
    refute defn[:ambiguous]
  end

  def test_error_definitions_report_an_overriding_guard_message
    parent = build_operation { guard(:closed, "Store is closed") { false } }
    child = Class.new(parent) { guard(:closed, "Store closed for inventory") { false } }

    defn = child.contract.error_definitions.find { |d| d[:code] == :closed }
    assert_equal "Store closed for inventory", defn[:message]
    refute defn[:ambiguous]
  end

  def test_error_definitions_omit_codes_from_overridden_rescue_handlers
    parent = build_operation { rescue_from KeyError, as: :missing_key }
    child = Class.new(parent) { rescue_from KeyError, as: :lookup_failed }

    codes = child.contract.error_definitions.map { |d| d[:code] }
    assert_equal [:lookup_failed], codes
    assert_equal({ "KeyError" => :lookup_failed }, child.explain[:rescue_from])
  end

  # --- isolation ---

  def test_contract_containers_are_frozen
    op = build_operation do
      prop :name, String
      error :taken, "Taken"
      guard(:closed, "Closed") { false }
      guard(:late, requires: :closed) { false }
    end

    c = op.contract
    assert c.params.frozen?
    assert c.errors.frozen?
    assert c.guards.frozen?
    assert c.guards.all?(&:frozen?)
    assert c.error_definitions.all?(&:frozen?)
    assert_raises(FrozenError) { c.to_h[:error_definitions].first[:sources] << :rescue }
    assert_raises(FrozenError) { c.guards.first[:requires] << :late }
    assert_raises(FrozenError) { c.guards.last[:requires] << :closed }
  end

  def test_guard_requires_is_copied_from_the_caller
    deps = [:first]
    op = build_operation do
      guard(:first) { false }
      guard(:second, requires: deps) { false }
    end

    refute deps.frozen?
    deps << :second
    assert_equal [:first], op.contract.guards.last[:requires]
  end

  def test_declared_strings_are_frozen_copies
    text = +"Places an order"
    desc = +"Customer email"
    message = +"Already taken"
    op = build_operation do
      description text
      prop :email, String, desc: desc
      error :taken, message
    end

    [text, desc, message].each { |s| refute s.frozen? }
    text << "!"
    desc << "!"
    message << "!"

    assert_equal "Places an order", op.description
    assert_equal "Customer email", op.prop_descriptions[:email]
    assert_equal "Already taken", op.contract.error_definitions.first[:message]
    assert op.description.frozen?
    assert op.prop_descriptions.frozen?
    assert_raises(FrozenError) { op.contract.to_h[:description] << "!" }
  end
end
