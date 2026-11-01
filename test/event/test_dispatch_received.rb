# frozen_string_literal: true

require "test_helper"

class TestDispatchReceived < Minitest::Test
  include EventHelpers

  def teardown
    Dex::Instrumentation.clear!
    super
  end

  def test_handlers_run_when_dispatched_via_received
    event_class = define_event("ReceivedEvent") { prop :x, Integer }
    seen = []
    define_handler("ReceivedHandler") do
      on Object.const_get("ReceivedEvent")
      define_method(:perform) { seen << event.x }
    end

    event = Dex::Event.reconstruct(event_class, { "x" => 7 }, build_event_metadata)
    Dex::Event.dispatch_received(event, origin: "other")

    assert_equal [7], seen
  end

  def test_event_received_notification_fires
    event_class = define_event("ReceivedEvent2") { prop :x, Integer }
    received = nil
    Dex::Instrumentation.subscribe(:event_received) do |_, payload|
      received = payload
    end

    event = Dex::Event.reconstruct(event_class, { "x" => 1 }, build_event_metadata)
    Dex::Event.dispatch_received(event, origin: "auth")

    assert_kind_of event_class, received[:event]
    assert_equal "auth", received[:origin]
    assert_equal event.trace_id, received[:trace_id]
  end

  def test_event_published_notification_does_not_fire
    event_class = define_event("ReceivedEvent3") { prop :x, Integer }
    fired = false
    Dex::Instrumentation.subscribe(:event_published) { |_, _| fired = true }

    event = Dex::Event.reconstruct(event_class, { "x" => 1 }, build_event_metadata)
    Dex::Event.dispatch_received(event, origin: "auth")

    refute fired, ":event_published must not fire on dispatch_received"
  end

  def test_event_store_is_not_called
    store_class = Class.new do
      @rows = []
      class << self
        attr_reader :rows
        def create!(**attrs)
          @rows << attrs
        end
      end
    end
    Dex.configure { |c| c.event_store = store_class }

    event_class = define_event("ReceivedEvent4") { prop :x, Integer }
    event = Dex::Event.reconstruct(event_class, { "x" => 1 }, build_event_metadata)
    Dex::Event.dispatch_received(event, origin: "auth")

    assert_empty store_class.rows
  ensure
    Dex.configure { |c| c.event_store = nil }
  end

  def test_suppression_still_applies
    event_class = define_event("ReceivedEvent5") { prop :x, Integer }
    seen = []
    define_handler("ReceivedHandler5") do
      on Object.const_get("ReceivedEvent5")
      define_method(:perform) { seen << event.x }
    end

    event = Dex::Event.reconstruct(event_class, { "x" => 1 }, build_event_metadata)
    Dex::Event.suppress(event_class) do
      Dex::Event.dispatch_received(event, origin: "auth")
    end

    assert_empty seen
  end

  def test_origin_service_is_set_on_event_metadata
    event_class = define_event("ReceivedEvent6") { prop :x, Integer }
    seen_origin = nil
    define_handler("ReceivedHandler6") do
      on Object.const_get("ReceivedEvent6")
      define_method(:perform) { seen_origin = event.metadata.origin_service }
    end

    event = Dex::Event.reconstruct(event_class, { "x" => 1 }, build_event_metadata)
    Dex::Event.dispatch_received(event, origin: "auth")

    assert_equal "auth", seen_origin
  end

  def test_nil_origin_does_not_set_origin_service_but_still_dispatches
    event_class = define_event("ReceivedEvent7") { prop :x, Integer }
    captured = nil
    define_handler("ReceivedHandler7") do
      on Object.const_get("ReceivedEvent7")
      define_method(:perform) { captured = event.metadata.origin_service }
    end

    fired = false
    Dex::Instrumentation.subscribe(:event_received) { |_, _| fired = true }

    event = Dex::Event.reconstruct(event_class, { "x" => 1 }, build_event_metadata)
    Dex::Event.dispatch_received(event, origin: nil)

    assert_nil captured
    assert fired, ":event_received should still fire with nil origin"
  end

  def test_integration_cycle_subscriber_to_event_published_does_not_echo_received
    event_class = define_event("ReceivedEvent8") { prop :x, Integer }

    subscriber_invocations = 0
    Dex::Instrumentation.subscribe(:event_published) { |_, _| subscriber_invocations += 1 }

    # Publishing once fires :event_published exactly once
    event_class.publish(x: 1)
    assert_equal 1, subscriber_invocations

    # Receiving does NOT re-fire :event_published
    event = Dex::Event.reconstruct(event_class, { "x" => 2 }, build_event_metadata)
    Dex::Event.dispatch_received(event, origin: "elsewhere")
    assert_equal 1, subscriber_invocations, "Received event must not trigger :event_published"
  end

  def test_dispatch_received_returns_the_dispatched_clone
    event_class = define_event("ReturnedEvent") { prop :x, Integer }
    event = Dex::Event.reconstruct(event_class, { "x" => 1 }, build_event_metadata)

    dispatched = Dex::Event.dispatch_received(event, origin: "auth")
    assert_equal "auth", dispatched.metadata.origin_service
    assert_equal 1, dispatched.x

    suppressed = Dex::Event.suppress(event_class) do
      Dex::Event.dispatch_received(event, origin: "auth")
    end
    assert_nil suppressed
  end

  def test_dispatch_received_does_not_mutate_input_event
    event_class = define_event("ReceivedEvent9") { prop :x, Integer }
    original = Dex::Event.reconstruct(event_class, { "x" => 3 }, build_event_metadata)

    Dex::Event.dispatch_received(original, origin: "somewhere")

    assert_nil original.metadata.origin_service
  end

  def test_origin_service_propagates_through_async_dispatch
    event_class = define_event("ReceivedAsync") { prop :x, Integer }
    seen_origin = nil
    define_handler("ReceivedAsyncHandler") do
      on Object.const_get("ReceivedAsync")
      mode :async
      define_method(:perform) { seen_origin = event.metadata.origin_service }
    end

    event = Dex::Event.reconstruct(event_class, { "x" => 1 }, build_event_metadata)
    # Other tests can leave jobs in the shared test adapter; perform only ours.
    ActiveJob::Base.queue_adapter.enqueued_jobs.clear
    Dex::Event.dispatch_received(event, origin: "upstream")

    enqueued = ActiveJob::Base.queue_adapter.enqueued_jobs.dup
    ActiveJob::Base.queue_adapter.enqueued_jobs.clear
    enqueued.each do |job|
      args = ActiveJob::Arguments.deserialize(job[:args]).first
      Dex::Event::Processor.new.perform(**args)
    end

    assert_equal "upstream", seen_origin,
      "async handlers must see origin_service in event.metadata"
  end

  def test_metadata_as_json_includes_origin_service_when_set
    event_class = define_event("WithOriginSer") { prop :x, Integer }
    event = Dex::Event.reconstruct(event_class, { "x" => 1 }, build_event_metadata)
    Dex::Event.dispatch_received(event, origin: "auth")

    # The dispatched clone carries origin; serializing it must round-trip.
    stamped = Dex::Event._with_origin(event, "auth")
    hash = stamped.metadata.as_json
    assert_equal "auth", hash["origin_service"]

    rebuilt = Dex::Event.reconstruct(event_class, { "x" => 1 }, hash)
    assert_equal "auth", rebuilt.metadata.origin_service
  end

  def test_metadata_as_json_omits_origin_service_when_nil
    event_class = define_event("NoOriginSer") { prop :x, Integer }
    event = event_class.new(x: 1)

    refute event.metadata.as_json.key?("origin_service"),
      "as_json must not include origin_service when it is nil"
  end

  def test_dispatch_received_raises_on_non_event_input
    err = assert_raises(ArgumentError) do
      Dex::Event.dispatch_received({ "fake" => "event" }, origin: "auth")
    end
    assert_match(/expects a Dex::Event instance/, err.message)
    assert_match(/Hash/, err.message)
  end

  def test_dispatch_received_raises_on_nil_input
    assert_raises(ArgumentError) { Dex::Event.dispatch_received(nil) }
  end

  def test_dispatch_received_rejects_non_string_origin
    event_class = define_event("OriginTypedEvent") { prop :x, Integer }
    event = Dex::Event.reconstruct(event_class, { "x" => 1 }, build_event_metadata)

    err = assert_raises(ArgumentError) do
      Dex::Event.dispatch_received(event, origin: 123)
    end
    assert_match(/origin: to be a non-empty String or nil/, err.message)
  end

  def test_dispatch_received_rejects_empty_string_origin
    event_class = define_event("OriginEmptyEvent") { prop :x, Integer }
    event = Dex::Event.reconstruct(event_class, { "x" => 1 }, build_event_metadata)

    assert_raises(ArgumentError) { Dex::Event.dispatch_received(event, origin: "") }
  end

  def test_event_ancestry_is_frozen_after_reconstruct
    event_class = define_event("AncestryFrozenEvent") { prop :x, Integer }
    ancestry = ["ev_parent"]
    event = Dex::Event.reconstruct(event_class, { "x" => 1 },
      build_event_metadata("event_ancestry" => ancestry))

    # Mutating the caller's array must not mutate the event's metadata.
    ancestry << "ev_sneaky"
    refute_includes event.metadata.event_ancestry, "ev_sneaky",
      "event_ancestry must not alias caller-owned arrays"
    assert event.metadata.event_ancestry.frozen?
  end
end
