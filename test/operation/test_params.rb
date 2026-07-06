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
end
