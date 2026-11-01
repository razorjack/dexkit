# frozen_string_literal: true

require "test_helper"

class TestTypesRef < Minitest::Test
  def setup
    setup_test_database
  end

  # === Coercion tests ===

  def test_accepts_model_instance_directly
    model = TestModel.create!(name: "Test")
    ref = Dex::RefType.new(TestModel)
    result = ref.coerce(model)

    assert_equal model, result
    assert_instance_of TestModel, result
  end

  def test_coerces_integer_id_to_record
    model = TestModel.create!(name: "Test")
    ref = Dex::RefType.new(TestModel)
    result = ref.coerce(model.id)

    assert_equal model.id, result.id
    assert_equal model.name, result.name
    assert_instance_of TestModel, result
  end

  def test_coerces_string_id_to_record
    model = TestModel.create!(name: "Test")
    ref = Dex::RefType.new(TestModel)
    result = ref.coerce(model.id.to_s)

    assert_equal model.id, result.id
    assert_equal model.name, result.name
    assert_instance_of TestModel, result
  end

  def test_raises_on_record_not_found
    ref = Dex::RefType.new(TestModel)

    assert_raises(ActiveRecord::RecordNotFound) do
      ref.coerce(99_999)
    end
  end

  # === Type behavior in operations ===

  def test_ref_prop_accepts_model_instance
    model = TestModel.create!(name: "Test")

    op = build_operation do
      prop :model, _Ref(TestModel)
      def perform = model.is_a?(TestModel)
    end

    assert op.new(model: model).call!
  end

  def test_ref_prop_coerces_id_to_model
    model = TestModel.create!(name: "Test")

    op = build_operation do
      prop :model, _Ref(TestModel)
      def perform = model
    end

    result = op.new(model: model.id).call!
    assert_instance_of TestModel, result
    assert_equal model.id, result.id
  end

  def test_model_methods_work_directly
    model = TestModel.create!(name: "OriginalName")

    op = build_operation do
      prop :model, _Ref(TestModel)
      def perform = model.name
    end

    assert_equal "OriginalName", op.new(model: model).call!
  end

  # === Serialization tests ===

  def test_as_json_returns_id_for_ref_props
    model = TestModel.create!(name: "Test")

    op = build_operation do
      prop :model, _Ref(TestModel)
      def perform = nil
    end

    instance = op.new(model: model)
    json = instance.props_to_h

    assert_equal({ "model" => model.id }, json)
  end

  def test_non_ref_props_serialize_normally
    model = TestModel.create!(name: "Test")

    op = build_operation do
      prop :model, _Ref(TestModel)
      prop :name, String
      prop :count, Integer
      def perform = nil
    end

    instance = op.new(model: model, name: "TestName", count: 42)
    json = instance.props_to_h

    expected = {
      "model" => model.id,
      "name" => "TestName",
      "count" => 42
    }
    assert_equal expected, json
  end

  def test_works_with_prop_and_coercion
    model = TestModel.create!(name: "Test")

    op = define_operation(:TestRefInParams) do
      prop :model, _Ref(TestModel)

      def perform
        model.is_a?(TestModel)
      end
    end

    result = op.new(model: model.id).call!
    assert result
  end

  def test_success_type_with_ref
    model = TestModel.create!(name: "Test")

    op = define_operation(:TestRefSuccessType) do
      success _Ref(TestModel)

      define_method(:perform) { model }
    end

    result = op.new.call!
    assert_instance_of TestModel, result
    assert_equal model.id, result.id
  end

  def test_props_to_h_serializes_refs_as_ids
    model = TestModel.create!(name: "Test")

    op_class = define_operation(:TestRefSerialization) do
      prop :model, _Ref(TestModel)
      success _Ref(TestModel)

      define_method(:perform) { model }
    end

    op = op_class.new(model: model.id)
    assert_equal({ "model" => model.id }, op.props_to_h)
  end

  # === Lock option tests ===
  #
  # coerce never locks - it runs during new(...), before the transaction
  # opens. Locking happens inside Layer::Transaction (see
  # test/operation/test_transaction.rb). coerce is a plain find.

  def test_lock_option_does_not_lock_on_coerce
    model = TestModel.create!(name: "Test")

    ref = Dex::RefType.new(TestModel, lock: true)
    TestModel.stub(:lock, ->(*) { raise "lock should not be called during coerce" }) do
      result = ref.coerce(model.id)
      assert_equal model, result
    end
  end

  def test_lock_option_skips_find_for_instance
    model = TestModel.create!(name: "Test")
    ref = Dex::RefType.new(TestModel, lock: true)
    result = ref.coerce(model)

    assert_equal model, result
  end

  def test_lock_option_skips_find_for_nil
    ref = Dex::RefType.new(TestModel, lock: true)
    result = ref.coerce(nil)

    assert_nil result
  end

  def test_lock_ref_rejected_outside_operation
    [Dex::Func, Dex::Event, Dex::Query].each do |base|
      error = assert_raises(ArgumentError) do
        Class.new(base) do
          prop :record, _Ref(TestModel, lock: true)
        end
      end
      assert_match(/only supported on Dex::Operation/, error.message)
    end
  end

  def test_lock_false_by_default
    model = TestModel.create!(name: "Test")
    ref = Dex::RefType.new(TestModel)

    # Should use model_class.find directly, not lock
    TestModel.stub(:find, model) do
      result = ref.coerce(model.id)
      assert_equal model, result
    end
  end

  # === Optional ref tests ===

  def test_optional_ref_works_with_nil
    op = build_operation do
      prop? :model, _Ref(TestModel)
      def perform = model
    end

    result = op.new(model: nil).call!
    assert_nil result
  end

  def test_optional_ref_works_with_instance
    model = TestModel.create!(name: "Test")

    op = build_operation do
      prop? :model, _Ref(TestModel)
      def perform = model
    end

    result = op.new(model: model).call!
    assert_equal model, result
    assert_instance_of TestModel, result
  end

  def test_optional_ref_works_with_id
    model = TestModel.create!(name: "Test")

    op = build_operation do
      prop? :model, _Ref(TestModel)
      def perform = model
    end

    result = op.new(model: model.id).call!
    assert_equal model.id, result.id
    assert_instance_of TestModel, result
  end

  def test_optional_ref_serializes_nil_correctly
    op = build_operation do
      prop? :model, _Ref(TestModel)
      def perform = nil
    end

    instance = op.new(model: nil)
    json = instance.props_to_h
    assert_equal({ "model" => nil }, json)
  end

  # === Wrapped ref shapes ===

  def test_wrapped_refs_coerce_ids_on_every_primitive
    model = TestModel.create!(name: "Test")

    [Dex::Operation, Dex::Func, Dex::Event].each do |base|
      klass = Class.new(base) do
        prop :one, _Nilable(_Ref(TestModel))
        prop :many, _Array(_Ref(TestModel))
        prop :maybe_many, _Nilable(_Array(_Ref(TestModel)))
      end

      instance = klass.new(one: model.id, many: [model.id], maybe_many: [model.id.to_s])

      assert_equal model, instance.one, base.name
      assert_equal [model], instance.many, base.name
      assert_equal [model], instance.maybe_many, base.name
    end
  end

  def test_wrapped_refs_keep_nil
    event = Class.new(Dex::Event) do
      prop :one, _Nilable(_Ref(TestModel))
      prop :many, _Array(_Nilable(_Ref(TestModel)))
    end

    instance = event.new(one: nil, many: [nil])

    assert_nil instance.one
    assert_equal [nil], instance.many
  end

  def test_unsupported_ref_nesting_raises_at_declaration
    shapes = {
      set: ->(ref) { _Set(ref) },
      nested_array: ->(ref) { _Array(_Array(ref)) },
      union: ->(ref) { _Union(ref, String) },
      nilable_union: ->(ref) { _Nilable(_Union(ref, String)) },
      hash_value: ->(ref) { _Hash(String, ref) },
      map: ->(ref) { _Map(order: ref) }
    }
    shapes.each_value do |shape|
      [Dex::Operation, Dex::Event].each do |base|
        error = assert_raises(ArgumentError) do
          Class.new(base) do
            prop :records, instance_exec(_Ref(TestModel), &shape)
          end
        end
        assert_match(/Property :records nests _Ref inside/, error.message)
        assert_match(/optionally wrapped in _Nilable and\/or one _Array/, error.message)
      end
    end
  end

  # === Case equality (===) ===

  def test_ref_type_matches_model_instance
    model = TestModel.create!(name: "Test")
    ref = Dex::RefType.new(TestModel)

    assert ref === model # rubocop:disable Style/CaseEquality
  end

  def test_ref_type_does_not_match_non_model
    ref = Dex::RefType.new(TestModel)

    refute ref === "not a model" # rubocop:disable Style/CaseEquality
  end
end
