# frozen_string_literal: true

require "test_helper"

class TestKioskManifest < Minitest::Test
  def setup
    setup_test_database
  end

  def build
    op = define_operation(:ManifestPlaceOp) do
      authorize false
      prop :quantity, Integer, desc: "How many"
      prop? :note, String
      error :out_of_stock, "Out of stock"
      def perform = { "ok" => true }
    end

    build_kiosk do
      description "Support agent tools"
      operation(op, as: "place_order", visible: true, params: :all,
        serialize: :value, errors: { out_of_stock: "Out of stock" },
        annotations: { destructive: true })
      operation(op, as: "staff_only", visible: ->(p) { p&.dig(:role) == "staff" },
        params: :all, serialize: :value, errors: {})
      explain true
    end
  end

  def test_manifest_is_actor_specific_and_visible_only
    kiosk = build

    anonymous = kiosk.manifest
    assert_equal %w[place_order explain], anonymous["items"].map { |i| i["name"] }

    staff = Dex.with_actor({ type: :user, id: 1, role: "staff" }) { kiosk.manifest }
    assert_equal %w[place_order staff_only explain], staff["items"].map { |i| i["name"] }
  end

  # --- visible: :authorized and visible: { subject:, to: } ---

  def visibility_kiosk(visible)
    op = @protected_op ||= define_operation(:ManifestProtectedOp) do
      authorize to: :run
      def perform = { "ok" => true }
    end

    build_kiosk do
      operation(op, as: "run", visible: visible, params: :all, serialize: :value, errors: {})
    end
  end

  def visible_names(kiosk)
    errors = []
    subscriber = Dex::Instrumentation.subscribe(:kiosk_dispatch_failed) do |_name, payload|
      errors << payload[:error_class]
    end
    names = Dex.with_actor({ type: :user, id: 1, role: "staff" }) do
      kiosk.manifest["items"].map { |item| item["name"] }
    end
    [names, errors]
  ensure
    Dex::Instrumentation.unsubscribe(subscriber)
  end

  def bridge_answering(answer)
    Object.new.tap { |bridge| bridge.define_singleton_method(:allowed?) { |_check| answer } }
  end

  def test_bridge_visibility_follows_the_bridge_answer
    [:authorized, { subject: TestModel, to: :index }].each do |visible|
      Dex.configure { |c| c.authorize_with = bridge_answering(true) }
      assert_equal [["run"], []], visible_names(visibility_kiosk(visible))

      Dex.configure { |c| c.authorize_with = bridge_answering(false) }
      assert_equal [[], []], visible_names(visibility_kiosk(visible))
    end
  end

  def test_bridge_visibility_reports_a_non_boolean_answer
    Dex.configure { |c| c.authorize_with = bridge_answering("yes") }

    [:authorized, { subject: TestModel, to: :index }].each do |visible|
      names, errors = visible_names(visibility_kiosk(visible))

      assert_empty names
      assert_equal ["Dex::Authorize::EvaluationError"], errors
    end
  end

  def test_bridge_visibility_reports_a_missing_bridge
    [:authorized, { subject: TestModel, to: :index }].each do |visible|
      names, errors = visible_names(visibility_kiosk(visible))

      assert_empty names
      assert_equal ["Dex::Authorize::EvaluationError"], errors
    end
  end

  def test_authorized_visibility_validates_bridge_capabilities
    bridge = bridge_answering(true)
    bridge.define_singleton_method(:capabilities) { [:policy] }
    Dex.configure { |c| c.authorize_with = bridge }
    op = define_operation(:ManifestNamespacedOp) do
      authorize to: :run, namespace: Kernel
      def perform = { "ok" => true }
    end
    kiosk = build_kiosk do
      operation(op, as: "run", visible: :authorized, params: :all, serialize: :value, errors: {})
    end

    names, errors = visible_names(kiosk)

    assert_empty names
    assert_equal ["Dex::Authorize::EvaluationError"], errors
  end

  def test_manifest_shape
    manifest = build.manifest

    assert_equal "Support agent tools", manifest["description"]

    item = manifest["items"].find { |i| i["name"] == "place_order" }
    assert_equal "operation", item["kind"]
    assert_equal({ "destructive" => true }, item["annotations"])
    assert_equal [{ "code" => "out_of_stock", "message" => "Out of stock" }], item["errors"]

    params = item["params"]
    assert_equal "object", params["type"]
    assert_equal ["quantity"], params["required"]
    assert_equal "integer", params.dig("properties", "quantity", "type")
    assert_equal "How many", params.dig("properties", "quantity", "description")
  end

  def test_manifest_passes_wire_strict
    # Every value in the manifest is primitive JSON data — re-normalizing
    # is a no-op, proving nothing unsafe slipped through.
    manifest = build.manifest

    assert_equal manifest, Dex::Wire::Strict.call(manifest)
  end

  def test_query_manifest_wraps_returns_in_envelope
    setup_query_database
    query_class = define_query(:ManifestSearch, scope_model: QueryUser) do
      prop? :status, String
      filter :status
      sort :name
    end

    kiosk = build_kiosk do
      query(query_class, as: "search", visible: true, params: :all,
        scope: -> { QueryUser.all }, limit: 10,
        serialize: ->(r) { { "name" => r.name } },
        returns: Dex::Operation._Hash(String, String))
    end

    item = kiosk.manifest["items"].first
    assert_equal "query", item["kind"]
    envelope = item["returns"]
    assert_equal "array", envelope.dig("properties", "records", "type")
    assert item.dig("params", "properties", "sort")
    assert item.dig("params", "properties", "limit")
  end
end
