# frozen_string_literal: true

require "test_helper"

class TestEventReconstruct < Minitest::Test
  include EventHelpers

  def test_reconstructs_event_with_same_prop_values
    event_class = define_event("SampleEvent") do
      prop :user_id, Integer
      prop :name, String
    end

    metadata = build_event_metadata
    event = Dex::Event.reconstruct(event_class, { "user_id" => 42, "name" => "Alice" }, metadata)

    assert_kind_of event_class, event
    assert_equal 42, event.user_id
    assert_equal "Alice", event.name
  end

  def test_reconstructed_payload_is_a_frozen_copy
    event_class = build_event { prop :tags, _Array(String) }
    payload = { "tags" => [+"vip"] }

    event = Dex::Event.reconstruct(event_class, payload, build_event_metadata)
    payload["tags"].first << "-changed"

    assert_equal ["vip"], event.tags
    assert_predicate event.tags, :frozen?
  end

  def test_conflicting_string_and_symbol_payload_keys_raise
    event_class = build_event { prop :tags, _Array(String) }

    error = assert_raises(ArgumentError) do
      Dex::Event.reconstruct(event_class, { "tags" => ["a"], :tags => ["b"] }, build_event_metadata)
    end
    assert_match(/has both a String and a Symbol key for :tags/, error.message)
  end

  def test_reconstructs_with_symbol_payload_keys
    event_class = define_event("SampleEvent2") do
      prop :x, Integer
    end

    metadata = build_event_metadata
    event = Dex::Event.reconstruct(event_class, { x: 5 }, metadata)

    assert_equal 5, event.x
  end

  def test_reconstructs_with_symbol_metadata_keys
    event_class = define_event("SampleEvent3") do
      prop :x, Integer
    end

    metadata = {
      id: "ev_sym",
      timestamp: Time.now.utc.iso8601(6),
      trace_id: "tr_sym",
      event_ancestry: []
    }
    event = Dex::Event.reconstruct(event_class, { "x" => 1 }, metadata)

    assert_equal "ev_sym", event.id
    assert_equal "tr_sym", event.trace_id
  end

  def test_string_class_name_resolves_via_const_get
    define_event("LookupByName") { prop :x, Integer }

    metadata = build_event_metadata
    event = Dex::Event.reconstruct("LookupByName", { "x" => 9 }, metadata)

    assert_equal 9, event.x
  end

  def test_unknown_class_name_raises
    err = assert_raises(ArgumentError) do
      Dex::Event.reconstruct("Nonexistent::Event", {}, build_event_metadata)
    end
    assert_match(/Unknown event class "Nonexistent::Event"/, err.message)
  end

  def test_non_hash_payload_raises_prescriptive_error
    event_class = define_event("BadPayloadSample") { prop :x, Integer }
    err = assert_raises(ArgumentError) do
      Dex::Event.reconstruct(event_class, "oops", build_event_metadata)
    end
    assert_match(/payload to be a Hash/, err.message)
  end

  def test_non_hash_metadata_raises_prescriptive_error
    event_class = define_event("BadMetadataSample") { prop :x, Integer }
    err = assert_raises(ArgumentError) do
      Dex::Event.reconstruct(event_class, { "x" => 1 }, "oops")
    end
    assert_match(/metadata to be a Hash/, err.message)
  end

  def test_malformed_metadata_missing_timestamp_raises
    event_class = define_event("SampleMissing") { prop :x, Integer }

    err = assert_raises(ArgumentError) do
      Dex::Event.reconstruct(event_class, { "x" => 1 }, { "id" => "ev_1", "trace_id" => "tr_1" })
    end
    assert_match(/timestamp/, err.message)
  end

  def test_malformed_metadata_missing_id_or_trace_id_raises
    event_class = define_event("SampleMissingIds") { prop :x, Integer }

    err = assert_raises(ArgumentError) do
      Dex::Event.reconstruct(event_class, { "x" => 1 }, build_event_metadata.except("id"))
    end
    assert_match(/metadata must include :id/, err.message)

    err = assert_raises(ArgumentError) do
      Dex::Event.reconstruct(event_class, { "x" => 1 }, build_event_metadata.except("trace_id"))
    end
    assert_match(/metadata must include :trace_id/, err.message)
  end

  def test_unknown_payload_key_raises
    event_class = define_event("UnknownKeySample") { prop :x, Integer }

    err = assert_raises(ArgumentError) do
      Dex::Event.reconstruct(event_class, { "x" => 1, "tyop" => true }, build_event_metadata)
    end
    assert_match(/unknown keys: "tyop"/, err.message)
    assert_match(/Declared props: :x/, err.message)
  end

  def test_mistyped_payload_value_raises
    event_class = define_event("MistypedSample") { prop :count, Integer }

    err = assert_raises(ArgumentError) do
      Dex::Event.reconstruct(event_class, { "count" => "nope" }, build_event_metadata)
    end
    assert_match(/invalid value for :count/, err.message)
    assert_match(/expected Integer, got "nope" \(String\)/, err.message)
  end

  def test_missing_required_prop_raises
    event_class = define_event("MissingPropSample") { prop :count, Integer }

    err = assert_raises(ArgumentError) do
      Dex::Event.reconstruct(event_class, {}, build_event_metadata)
    end
    assert_match(/missing required prop :count/, err.message)
  end

  def test_omitted_optional_prop_reconstructs_as_nil
    event_class = define_event("OptionalPropSample") do
      prop :x, Integer
      prop? :note, String
    end

    event = Dex::Event.reconstruct(event_class, { "x" => 1 }, build_event_metadata)
    assert_nil event.note
  end

  def test_complex_types_round_trip
    event_class = define_event("ComplexSample") do
      prop :items, _Array(Hash)
      prop :tags, _Array(String)
    end

    original = event_class.new(items: [{ "k" => 1 }], tags: %w[a b])
    payload = original.props_to_h
    metadata = build_event_metadata

    event = Dex::Event.reconstruct(event_class, payload, metadata)

    assert_equal [{ "k" => 1 }], event.items
    assert_equal %w[a b], event.tags
  end

  def test_reconstructed_event_is_frozen
    event_class = define_event("FrozenSample") { prop :x, Integer }

    event = Dex::Event.reconstruct(event_class, { "x" => 1 }, build_event_metadata)

    assert event.frozen?
  end
end
