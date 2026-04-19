# frozen_string_literal: true

require "test_helper"

class TestInstrumentation < Minitest::Test
  def teardown
    Dex::Instrumentation.clear!
    super
  end

  def test_subscribe_and_notify_roundtrip
    received = []
    Dex::Instrumentation.subscribe(:ping) { |name, payload| received << [name, payload] }

    Dex::Instrumentation.notify(:ping, foo: 1)

    assert_equal [[:ping, { foo: 1 }]], received
  end

  def test_multiple_subscribers_fire_in_registration_order
    order = []
    Dex::Instrumentation.subscribe(:ping) { |_, _| order << :first }
    Dex::Instrumentation.subscribe(:ping) { |_, _| order << :second }
    Dex::Instrumentation.subscribe(:ping) { |_, _| order << :third }

    Dex::Instrumentation.notify(:ping)

    assert_equal %i[first second third], order
  end

  def test_subscribers_for_different_events_are_isolated
    ping = []
    pong = []
    Dex::Instrumentation.subscribe(:ping) { |name, _| ping << name }
    Dex::Instrumentation.subscribe(:pong) { |name, _| pong << name }

    Dex::Instrumentation.notify(:ping)
    Dex::Instrumentation.notify(:pong)

    assert_equal [:ping], ping
    assert_equal [:pong], pong
  end

  def test_subscribe_with_multiple_event_names
    received = []
    Dex::Instrumentation.subscribe(:a, :b, :c) { |name, _| received << name }

    Dex::Instrumentation.notify(:a)
    Dex::Instrumentation.notify(:b)
    Dex::Instrumentation.notify(:d)
    Dex::Instrumentation.notify(:c)

    assert_equal %i[a b c], received
  end

  def test_subscribe_all_fires_for_every_event
    received = []
    Dex::Instrumentation.subscribe_all { |name, payload| received << [name, payload] }

    Dex::Instrumentation.notify(:a, x: 1)
    Dex::Instrumentation.notify(:b, y: 2)

    assert_equal [[:a, { x: 1 }], [:b, { y: 2 }]], received
  end

  def test_notify_without_subscribers_is_noop
    Dex::Instrumentation.notify(:nobody_listening, anything: "goes")
    # No exception means success.
    assert true
  end

  def test_clear_removes_all_subscribers_and_catch_all
    seen = []
    Dex::Instrumentation.subscribe(:a) { |_, _| seen << :direct }
    Dex::Instrumentation.subscribe_all { |_, _| seen << :catch_all }
    Dex::Instrumentation.clear!

    Dex::Instrumentation.notify(:a)

    assert_empty seen
  end

  def test_subscribe_without_block_raises
    assert_raises(ArgumentError) { Dex::Instrumentation.subscribe(:a) }
  end

  def test_subscribe_with_no_event_names_raises
    assert_raises(ArgumentError) { Dex::Instrumentation.subscribe { nil } }
  end

  def test_subscribe_all_without_block_raises
    assert_raises(ArgumentError) { Dex::Instrumentation.subscribe_all }
  end

  def test_payload_kwargs_reach_subscriber_as_symbol_hash
    received = nil
    Dex::Instrumentation.subscribe(:ping) { |_, payload| received = payload }

    Dex::Instrumentation.notify(:ping, a: 1, b: "two", c: [1, 2])

    assert_equal({ a: 1, b: "two", c: [1, 2] }, received)
  end

  def test_catch_all_and_direct_subscribers_both_fire
    received = []
    Dex::Instrumentation.subscribe(:ping) { |_, _| received << :direct }
    Dex::Instrumentation.subscribe_all { |_, _| received << :catch_all }

    Dex::Instrumentation.notify(:ping)

    assert_equal %i[direct catch_all], received
  end
end
