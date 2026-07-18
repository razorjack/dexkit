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
