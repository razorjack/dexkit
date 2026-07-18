# frozen_string_literal: true

require "test_helper"
require "bigdecimal"

class TestWireStrict < Minitest::Test
  # --- accepted values ---

  def test_passes_primitives_through
    assert_nil Dex::Wire::Strict.call(nil)
    assert_equal true, Dex::Wire::Strict.call(true)
    assert_equal false, Dex::Wire::Strict.call(false)
    assert_equal "text", Dex::Wire::Strict.call("text")
    assert_equal 42, Dex::Wire::Strict.call(42)
    assert_in_delta 1.5, Dex::Wire::Strict.call(1.5)
  end

  def test_normalizes_symbols_to_strings
    assert_equal "pending", Dex::Wire::Strict.call(:pending)
  end

  def test_normalizes_hash_keys_to_strings
    result = Dex::Wire::Strict.call({ :status => :ok, "count" => 2 })

    assert_equal({ "status" => "ok", "count" => 2 }, result)
  end

  def test_normalizes_nested_structures
    result = Dex::Wire::Strict.call({ items: [{ id: 1 }, { id: 2 }] })

    assert_equal({ "items" => [{ "id" => 1 }, { "id" => 2 }] }, result)
  end

  def test_returns_new_hashes
    original = { a: 1 }

    refute_same original, Dex::Wire::Strict.call(original)
  end

  # --- rejected values ---

  def test_rejects_arbitrary_objects_with_path
    error = assert_raises(Dex::Wire::UnsafeValue) do
      Dex::Wire::Strict.call({ order: Object.new })
    end

    assert_match(/Object values are not allowed/, error.message)
    assert_equal "$.order", error.path
  end

  def test_rejects_time_with_conversion_hint
    error = assert_raises(Dex::Wire::UnsafeValue) do
      Dex::Wire::Strict.call({ created_at: Time.now })
    end

    assert_match(/iso8601/, error.message)
    assert_equal "$.created_at", error.path
  end

  def test_rejects_date
    error = assert_raises(Dex::Wire::UnsafeValue) do
      Dex::Wire::Strict.call(Date.new(2026, 1, 1))
    end

    assert_equal "$", error.path
  end

  def test_rejects_big_decimal_with_hint
    error = assert_raises(Dex::Wire::UnsafeValue) do
      Dex::Wire::Strict.call(BigDecimal("1.5"))
    end

    assert_match(/BigDecimal/, error.message)
  end

  def test_rejects_nan_and_infinity
    error = assert_raises(Dex::Wire::UnsafeValue) { Dex::Wire::Strict.call({ rate: Float::NAN }) }
    assert_match(/NaN/, error.message)

    error = assert_raises(Dex::Wire::UnsafeValue) { Dex::Wire::Strict.call([Float::INFINITY]) }
    assert_match(/Infinite/, error.message)
    assert_equal "$[0]", error.path
  end

  def test_rejects_duplicate_keys_after_stringification
    error = assert_raises(Dex::Wire::UnsafeValue) do
      Dex::Wire::Strict.call({ "order" => 1, :order => 2 })
    end

    assert_match(/Duplicate key "order"/, error.message)
  end

  def test_rejects_non_string_symbol_keys
    error = assert_raises(Dex::Wire::UnsafeValue) do
      Dex::Wire::Strict.call({ 42 => "x" })
    end

    assert_match(/42 \(Integer\)/, error.message)
  end

  def test_rejects_cycles
    a = { name: "a" }
    a[:self] = a

    error = assert_raises(Dex::Wire::UnsafeValue) { Dex::Wire::Strict.call(a) }

    assert_match(/Circular reference/, error.message)
  end

  def test_shared_subtrees_are_not_cycles
    shared = { id: 1 }
    result = Dex::Wire::Strict.call({ a: shared, b: shared })

    assert_equal({ "a" => { "id" => 1 }, "b" => { "id" => 1 } }, result)
  end

  def test_rejects_excessive_depth
    deep = "leaf"
    100.times { deep = [deep] }

    error = assert_raises(Dex::Wire::UnsafeValue) { Dex::Wire::Strict.call(deep) }

    assert_match(/deeper than #{Dex::Wire::Strict::MAX_DEPTH} levels/, error.message)
  end

  def test_rejects_models
    setup_test_database

    error = assert_raises(Dex::Wire::UnsafeValue) do
      Dex::Wire::Strict.call({ record: TestModel.new(name: "x") })
    end

    assert_match(/TestModel/, error.message)
    assert_equal "$.record", error.path
  end
end
