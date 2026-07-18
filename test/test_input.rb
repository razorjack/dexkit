# frozen_string_literal: true

require "test_helper"

class TestInput < Minitest::Test
  class Sample; end

  PROJECTION = %i[order reason].freeze

  def prepare(hash, projection: PROJECTION, values: :strict)
    Dex::Input.prepare(Sample, hash, projection: projection, values: values)
  end

  # --- prepare ---

  def test_returns_symbol_keyed_hash
    assert_equal({ order: "ord_1", reason: "dup" },
      prepare({ "order" => "ord_1", :reason => "dup" }))
  end

  def test_missing_keys_stay_missing
    assert_equal({ order: "ord_1" }, prepare({ "order" => "ord_1" }))
    assert_empty(prepare({}))
  end

  def test_strict_values_are_normalized
    result = prepare({ order: :ord_1, reason: { note: :late } })

    assert_equal "ord_1", result[:order]
    assert_equal({ "note" => "late" }, result[:reason])
  end

  def test_raw_values_pass_through
    time = Time.now
    result = prepare({ order: time }, values: :raw)

    assert_same time, result[:order]
  end

  def test_rejects_non_hash
    error = assert_raises(Dex::InvalidInput) { prepare("nope") }

    assert_match(/expects a Hash of params, got String/, error.message)
    refute_match(/nope/, error.message)
  end

  def test_rejects_unknown_keys
    error = assert_raises(Dex::InvalidInput) { prepare({ "orderr" => 1 }) }

    assert_match(/unknown key "orderr"/, error.message)
    assert_match(/Allowed keys: :order, :reason/, error.message)
    assert_equal "$.orderr", error.path
  end

  def test_rejects_duplicate_string_symbol_keys
    error = assert_raises(Dex::InvalidInput) do
      prepare({ "order" => 1, :order => 2 })
    end

    assert_match(/"order" as both a String and a Symbol key/, error.message)
    assert_equal "$.order", error.path
  end

  def test_rejects_non_string_symbol_keys
    error = assert_raises(Dex::InvalidInput) { prepare({ 42 => 1 }) }

    assert_match(/Integer key/, error.message)
  end

  def test_strict_rejects_unsafe_values_without_echoing
    error = assert_raises(Dex::InvalidInput) do
      prepare({ order: { at: Time.now } })
    end

    assert_match(/unsafe value for "order"/, error.message)
    assert_match(/Time/, error.message)
    assert_equal "$.order.at", error.path
  end

  def test_rejects_invalid_values_mode
    assert_raises(ArgumentError) { prepare({}, values: :lenient) }
  end

  # --- pagination ---

  def test_pagination_defaults
    assert_equal({ limit: 50, offset: 0 }, Dex::Input.pagination(default_limit: 50))
  end

  def test_pagination_accepts_integers_and_integer_strings
    result = Dex::Input.pagination(limit: "25", offset: 100, default_limit: 50)

    assert_equal({ limit: 25, offset: 100 }, result)
  end

  def test_pagination_rejects_limit_out_of_bounds
    error = assert_raises(Dex::InvalidInput) do
      Dex::Input.pagination(limit: 51, default_limit: 50)
    end
    assert_match(/limit must be between 1 and 50/, error.message)
    assert_equal "$.limit", error.path

    assert_raises(Dex::InvalidInput) { Dex::Input.pagination(limit: 0, default_limit: 50) }
  end

  def test_pagination_max_limit_raises_the_ceiling
    result = Dex::Input.pagination(limit: 80, default_limit: 50, max_limit: 100)

    assert_equal 80, result[:limit]
  end

  def test_pagination_rejects_offset_beyond_max
    error = assert_raises(Dex::InvalidInput) do
      Dex::Input.pagination(offset: 10_001, default_limit: 50)
    end
    assert_match(/offset must be between 0 and 10000/, error.message)

    assert_raises(Dex::InvalidInput) do
      Dex::Input.pagination(offset: 5001, default_limit: 50, max_offset: 5_000)
    end
  end

  def test_pagination_rejects_non_integers
    error = assert_raises(Dex::InvalidInput) do
      Dex::Input.pagination(limit: "10.5", default_limit: 50)
    end
    assert_match(/limit must be an Integer/, error.message)

    assert_raises(Dex::InvalidInput) { Dex::Input.pagination(offset: [], default_limit: 50) }
    assert_raises(Dex::InvalidInput) { Dex::Input.pagination(offset: -1, default_limit: 50) }
  end
end
