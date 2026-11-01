# frozen_string_literal: true

require "test_helper"

class WebhookPropsTest < Minitest::Test
  PAYLOAD = {
    "id" => "evt_1",
    "type" => "charge.succeeded",
    "created" => 1_700_000_000,
    "data" => {
      "object" => {
        "id" => "ch_9",
        "amount" => 4999,
        "receipt_email" => nil,
        "metadata" => { "0" => "zero" }
      },
      "lines" => [{ "id" => "li_1" }, { "id" => "li_2" }]
    }
  }.freeze

  def extract(payload = PAYLOAD, &block)
    klass = build_webhook(&block)
    Dex::Webhook::Extraction.extract(klass, payload)
  end

  # --- declaration ---

  def test_at_defaults_to_the_prop_name_at_the_top_level
    values = extract { prop :id, String }
    assert_equal "evt_1", values[:id]
  end

  def test_string_paths_are_dot_separated
    values = extract do
      prop :charge_id, String, at: "data.object.id"
      prop :amount, Integer, at: "data.object.amount"
    end
    assert_equal "ch_9", values[:charge_id]
    assert_equal 4999, values[:amount]
  end

  def test_integer_looking_segments_index_arrays
    values = extract { prop :line_id, String, at: "data.lines.0.id" }
    assert_equal "li_1", values[:line_id]
  end

  def test_array_paths_express_numeric_hash_keys
    values = extract { prop :zero, String, at: ["data", "object", "metadata", "0"] }
    assert_equal "zero", values[:zero]
  end

  def test_a_numeric_segment_never_enters_a_hash
    error = assert_raises(Dex::InvalidInput) do
      extract { prop :zero, String, at: "data.object.metadata.0" }
    end
    assert_match(/no value there/, error.message)
  end

  def test_hash_props_grab_subtrees
    values = extract { prop :charge, Hash, at: "data.object" }
    assert_equal "ch_9", values[:charge]["id"]
  end

  def test_coerce_transforms_the_raw_value
    values = extract { prop :created, Time, at: "created", coerce: ->(v) { Time.at(v).utc } }
    assert_equal Time.at(1_700_000_000).utc, values[:created]
  end

  def test_optional_props_resolve_absent_and_null_paths_to_nil
    values = extract do
      prop? :receipt_email, String, at: "data.object.receipt_email"
      prop? :missing, String, at: "data.object.nope"
    end
    assert_nil values[:receipt_email]
    assert_nil values[:missing]
  end

  def test_at_rejects_blank_paths_and_bad_segments
    error = assert_raises(ArgumentError) { build_webhook { prop :a, String, at: "" } }
    assert_match(/at: must not be blank/, error.message)

    error = assert_raises(ArgumentError) { build_webhook { prop :a, String, at: "a..b" } }
    assert_match(/empty segment/, error.message)
    assert_match(/Array form for keys that contain dots/, error.message)

    error = assert_raises(ArgumentError) { build_webhook { prop :a, String, at: ["a", 1.5] } }
    assert_match(/segments must be Strings\/Symbols \(hash keys\) or Integers/, error.message)

    error = assert_raises(ArgumentError) { build_webhook { prop :a, String, at: 42 } }
    assert_match(/at: must be a String path/, error.message)
  end

  def test_coerce_must_be_callable
    error = assert_raises(ArgumentError) { build_webhook { prop :a, String, coerce: :upcase } }
    assert_match(/coerce: must respond to #call/, error.message)
  end

  def test_ref_props_are_rejected_at_declaration
    [->(ref) { ref }, ->(ref) { _Union(ref, String) }].each do |shape|
      error = assert_raises(ArgumentError) do
        build_webhook { prop :order, instance_exec(_Ref(Class.new), &shape) }
      end
      assert_match(/uses _Ref, which is rejected on webhook props/, error.message)
      assert_match(/forged payload/, error.message)
      assert_match(/authorized operation/, error.message)
    end
  end

  def test_reserved_prop_names_are_rejected
    error = assert_raises(ArgumentError) { build_webhook { prop :payload, String } }
    assert_match(/reserved/, error.message)
  end

  # --- extraction failures are value-blind Dex::InvalidInput ---

  def test_missing_required_path_is_invalid_input_with_path_and_type
    error = assert_raises(Dex::InvalidInput) do
      extract { prop :order_id, String, at: "data.object.order" }
    end
    assert_match(/requires prop :order_id at \$\.data\.object\.order/, error.message)
    assert_equal "$.data.object.order", error.path
    assert_equal "String", error.expected
  end

  def test_type_mismatch_is_invalid_input_without_the_value
    error = assert_raises(Dex::InvalidInput) do
      extract { prop :amount, String, at: "data.object.amount" }
    end
    assert_match(/does not match its declared type/, error.message)
    assert_match(/Expected String/, error.message)
    refute_match(/4999/, error.message)
  end

  def test_coerce_failure_is_invalid_input_never_silently_nil
    error = assert_raises(Dex::InvalidInput) do
      extract { prop :created, Time, at: "type", coerce: ->(v) { Time.at(Integer(v, 10)) } }
    end
    assert_match(/could not coerce prop :created/, error.message)
    refute_match(/charge\.succeeded/, error.message)
  end

  def test_any_coerce_exception_is_malformed_not_a_failure
    error = assert_raises(Dex::InvalidInput) do
      extract { prop :charge, Hash, at: "type", coerce: ->(v) { JSON.parse(v) } }
    end
    assert_match(/could not coerce prop :charge/, error.message)
    # Value-blind even for parser exceptions that echo their input.
    refute_match(/charge\.succeeded/, error.message)
  end

  # --- serialized-boundary coercion ---

  def test_string_values_coerce_into_declared_scalar_types
    payload = { "amount" => "4999", "ratio" => "0.5", "paid_at" => "2026-07-19T12:00:00Z" }
    values = extract(payload) do
      prop :amount, Integer
      prop :ratio, Float
      prop :paid_at, Time
    end
    assert_equal 4999, values[:amount]
    assert_in_delta 0.5, values[:ratio]
    assert_equal Time.parse("2026-07-19T12:00:00Z"), values[:paid_at]
  end

  def test_array_props_coerce_each_element
    payload = { "ids" => %w[1 2 3] }
    values = extract(payload) { prop :ids, _Array(Integer) }
    assert_equal [1, 2, 3], values[:ids]
  end

  def test_unparseable_strings_are_invalid_input
    error = assert_raises(Dex::InvalidInput) do
      extract({ "amount" => "lots" }) { prop :amount, Integer }
    end
    assert_match(/could not coerce prop :amount/, error.message)
    refute_match(/lots/, error.message)
  end

  def test_a_declared_default_owns_the_absent_path
    values = extract do
      prop :currency, String, at: "data.currency", default: -> { "usd" }
    end
    refute values.key?(:currency)

    klass = build_webhook do
      prop :currency, String, at: "data.currency", default: -> { "usd" }
    end
    instance = klass.new(**Dex::Webhook::Extraction.extract(klass, PAYLOAD))
    assert_equal "usd", instance.currency
  end

  def test_falsy_defaults_still_apply
    klass = build_webhook do
      prop :gift, _Boolean, at: "data.gift", default: false
    end
    instance = klass.new(**Dex::Webhook::Extraction.extract(klass, PAYLOAD))
    assert_equal false, instance.gift
  end

  def test_an_optional_prop_with_a_default_distinguishes_missing_from_explicit_null
    klass = build_webhook do
      prop? :receipt_email, String, at: "data.object.receipt_email",
        default: -> { "billing@example.com" }
    end

    # Explicit null in the payload is the provider's value — stays nil.
    values = Dex::Webhook::Extraction.extract(klass, PAYLOAD)
    assert values.key?(:receipt_email)
    assert_nil values[:receipt_email]

    # A missing path falls through to the declared default.
    instance = klass.new(**Dex::Webhook::Extraction.extract(klass, { "data" => {} }))
    assert_equal "billing@example.com", instance.receipt_email
  end

  # --- inheritance ---

  def test_paths_and_coercions_are_inherited_and_overridable
    base = build_webhook { prop :charge_id, String, at: "data.object.id" }
    leaf = Class.new(base) { prop :charge_id, String, at: "data.object.charge" }

    assert_equal ["data", "object", "id"], base._webhook_prop_path(:charge_id)
    assert_equal ["data", "object", "charge"], leaf._webhook_prop_path(:charge_id)
  end
end
