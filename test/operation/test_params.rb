# frozen_string_literal: true

require "test_helper"

class TestOperationParams < Minitest::Test
  def setup
    setup_test_database
  end

  def test_parameters_and_perform
    op = operation(params: { name: String, spy: Object }) do
      spy.puts name
    end

    logger = Minitest::Mock.new
    logger.expect :puts, nil, ["Test test"]

    op.new(name: "Test test", spy: logger).call!
    assert_mock logger
  end

  def test_required_params_raise_when_missing
    op = operation(params: { name: String }) do
      name
    end

    assert_raises(ArgumentError) { op.new }
  end

  # prop type validation at declaration

  def test_prop_rejects_literal_value_types
    error = assert_raises(ArgumentError) do
      build_operation { prop :email, 123 }
    end
    assert_match(/expects a type/, error.message)
    assert_match(/literal value 123/, error.message)
    assert_match(/_Integer or Integer/, error.message)

    assert_raises(ArgumentError) { build_operation { prop :x, "str" } }
    assert_raises(ArgumentError) { build_operation { prop :x, :sym } }
    assert_raises(ArgumentError) { build_operation { prop :x, true } }
  end

  def test_prop_rejects_nil_type
    error = assert_raises(ArgumentError) do
      build_operation { prop :x, nil }
    end
    assert_match(/no type/, error.message)
  end

  def test_prop_optional_rejects_literal_value_types
    assert_raises(ArgumentError) { build_operation { prop? :x, 123 } }
    assert_raises(ArgumentError) { build_operation { prop? :x, nil } }
  end

  def test_prop_accepts_real_types
    op = build_operation do
      prop :age, (18..65)
      prop :code, /\A[A-Z]{3}\z/
      prop :name, String
      prop :tags, _Array(String)
      def perform = [age, code, name, tags]
    end
    result = op.new(age: 30, code: "ABC", name: "x", tags: ["a"]).call!
    assert_equal [30, "ABC", "x", ["a"]], result
  end

  # --- private and overridden readers ---

  def test_private_readers_work_in_props_to_h_and_explain
    op = build_operation do
      prop :token, String, reader: :private
      prop :note, String, reader: false
      prop :locale, Symbol, reader: :private
      context :locale
      def perform = token
    end

    instance = op.new(token: "abc", note: "n", locale: :en)
    assert_equal({ "token" => "abc", "note" => "n", "locale" => "en" }, instance.props_to_h)
    refute instance.respond_to?(:token)

    info = op.explain(token: "abc", note: "n", locale: :en)
    assert_equal({ token: "abc", note: "n", locale: :en }, info[:props])
    assert_equal({ locale: :en }, info[:context][:resolved])
    assert_equal "abc", op.call!(token: "abc", note: "n", locale: :en)
  end

  def test_overridden_readers_are_used_by_framework_consumers
    op = build_operation do
      prop :email, String, reader: :private
      def perform = email

      private def email = super.downcase
    end

    assert_equal({ "email" => "a@b.c" }, op.new(email: "A@B.C").props_to_h)
    assert_equal "a@b.c", op.call!(email: "A@B.C")
  end

  def test_private_locked_ref_is_locked
    setup_test_database
    model = TestModel.create!(name: "Lock")
    locked = []
    spy_model = Class.new(TestModel) do
      define_method(:lock!) do |*args|
        locked << id
        super(*args)
      end
    end

    op = build_operation do
      prop :record, _Ref(spy_model, lock: true), reader: :private
      def perform = record.name
    end

    assert_equal "Lock", op.call!(record: model.id)
    assert_equal [model.id], locked
  end

  def test_private_record_authorization_target
    setup_test_database
    record = TestModel.create!(name: "target")
    seen = []
    op = define_operation(:PrivateReaderAuthorizeOp) do
      prop :model, _Ref(TestModel), reader: :private
      authorize :model, to: :update
      def perform = model.name
    end

    bridge = Object.new
    bridge.define_singleton_method(:allowed?) do |check|
      seen << check.target
      true
    end
    Dex.configure { |c| c.authorize_with = bridge }

    assert_equal "target", op.call!(model: record.id)
    assert_equal [record.id], seen.map(&:id)
  ensure
    Dex.configure { |c| c.authorize_with = nil }
  end
end
