# frozen_string_literal: true

require "test_helper"

class TestFrameExternal < Minitest::Test
  def test_creates_frame_with_all_fields
    frame = Dex::Trace::Frame::External.new(
      id: "ext_abc",
      kind: "webhook",
      target: "stripe.charge",
      duration_ms: 42.5
    )

    assert_equal "ext_abc", frame.id
    assert_equal "webhook", frame.kind
    assert_equal "stripe.charge", frame.target
    assert_equal 42.5, frame.duration_ms
  end

  def test_type_returns_external_symbol
    frame = Dex::Trace::Frame::External.new(id: "ext_1", kind: "remote", target: "orders.place", duration_ms: nil)
    assert_equal :external, frame.type
  end

  def test_to_h_roundtrips_through_frame_build
    original = Dex::Trace::Frame::External.new(
      id: "ext_xyz",
      kind: "remote",
      target: "orders.place",
      duration_ms: 12.3
    )
    hash = original.to_h
    rebuilt = Dex::Trace::Frame.build(hash)

    assert_equal original, rebuilt
  end

  def test_to_s_includes_target_kind_and_duration
    frame = Dex::Trace::Frame::External.new(
      id: nil, kind: "webhook", target: "stripe.charge", duration_ms: 50
    )
    assert_equal "stripe.charge [webhook, 50ms]", frame.to_s
  end

  def test_to_s_omits_duration_when_nil
    frame = Dex::Trace::Frame::External.new(
      id: nil, kind: "webhook", target: "stripe.charge", duration_ms: nil
    )
    assert_equal "stripe.charge [webhook]", frame.to_s
  end

  def test_to_s_with_only_target
    frame = Dex::Trace::Frame::External.new(id: nil, kind: nil, target: "stripe.charge", duration_ms: nil)
    assert_equal "stripe.charge", frame.to_s
  end

  def test_to_s_with_only_kind
    frame = Dex::Trace::Frame::External.new(id: nil, kind: "webhook", target: nil, duration_ms: nil)
    assert_equal "[webhook]", frame.to_s
  end

  def test_to_s_with_no_labels_defaults_to_external
    frame = Dex::Trace::Frame::External.new(id: nil, kind: nil, target: nil, duration_ms: nil)
    assert_equal "external", frame.to_s
  end

  def test_to_s_with_no_labels_and_duration
    frame = Dex::Trace::Frame::External.new(id: nil, kind: nil, target: nil, duration_ms: 12)
    assert_equal "external [12ms]", frame.to_s
  end

  def test_integrates_with_trace_with_frame
    frame = Dex::Trace::Frame::External.new(
      id: "ext_inside", kind: "remote", target: "orders.place", duration_ms: nil
    )

    Dex::Trace.start(trace_id: "tr_ext") do
      observed = nil
      Dex::Trace.with_frame(frame) do
        observed = Dex::Trace.current.last
      end

      assert_equal frame, observed
      refute_includes Dex::Trace.current, frame, "frame must be popped after block"
    end
  end

  def test_serializes_and_restores_via_dump_and_restore
    frame = Dex::Trace::Frame::External.new(
      id: "ext_ser", kind: "webhook", target: "stripe.charge", duration_ms: 99
    )

    dumped = Dex::Trace.start(trace_id: "tr_dump") do
      Dex::Trace.push(frame)
      Dex::Trace.dump
    end

    restored_frame = nil
    Dex::Trace.restore(dumped) do
      restored_frame = Dex::Trace.current.last
    end

    assert_instance_of Dex::Trace::Frame::External, restored_frame
    assert_equal frame, restored_frame
  end

  def test_frame_build_accepts_string_keys
    hash = {
      "type" => "external",
      "id" => "ext_str",
      "kind" => "webhook",
      "target" => "stripe.charge",
      "duration_ms" => 7
    }
    frame = Dex::Trace::Frame.build(hash)

    assert_instance_of Dex::Trace::Frame::External, frame
    assert_equal "ext_str", frame.id
    assert_equal "webhook", frame.kind
    assert_equal "stripe.charge", frame.target
    assert_equal 7, frame.duration_ms
  end

  def test_external_is_listed_in_types_constant
    assert_includes Dex::Trace::Frame::TYPES, :external
  end
end
