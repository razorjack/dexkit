# frozen_string_literal: true

require "test_helper"

class TestContext < Minitest::Test
  def setup
    setup_test_database
  end

  def test_context_values_are_frozen_copies
    tags = ["vip"]
    settings = { locale: +"en", flags: [+"beta"] }

    Dex.with_context(tags: tags, settings: settings) do
      assert Dex.context.frozen?
      assert Dex.context[:tags].frozen?
      assert Dex.context[:settings][:flags].first.frozen?

      tags << "late"
      settings[:locale] << "-GB"
      assert_equal ["vip"], Dex.context[:tags]
      assert_equal "en", Dex.context[:settings][:locale]
    end

    refute tags.frozen?
    refute settings[:locale].frozen?
  end

  def test_reader_cannot_change_sibling_or_child_scopes
    Dex.with_context(tags: ["vip"]) do
      assert_raises(FrozenError) { Dex.context[:tags] << "x" }
      assert_raises(FrozenError) { Dex.context[:extra] = 1 }

      Dex.with_context(locale: "en") do
        assert_equal ["vip"], Dex.context[:tags]
        assert Dex.context[:tags].frozen?
      end

      Dex.with_context(tags: ["other"]) { assert_equal ["other"], Dex.context[:tags] }
      assert_equal ["vip"], Dex.context[:tags]
    end
  end

  def test_models_keep_identity_and_stay_unfrozen
    model = TestModel.create!(name: "tenant")
    op = build_operation do
      prop :tenant, TestModel
      context :tenant
      def perform = tenant
    end

    Dex.with_context(tenant: model, nested: { tenant: model }) do
      assert_same model, Dex.context[:tenant]
      assert_same model, Dex.context[:nested][:tenant]
      assert_same model, op.call!
    end
    refute model.frozen?
  end

  def test_indifferent_access_keeps_symbol_lookup
    params = ActiveSupport::HashWithIndifferentAccess.new("region" => "eu", "filters" => { "kind" => "a" })

    Dex.with_context(params: params) do
      copy = Dex.context[:params]
      assert_instance_of ActiveSupport::HashWithIndifferentAccess, copy
      assert copy.frozen?
      assert_equal "eu", copy[:region]
      assert_equal "a", copy[:filters][:kind]
    end
    refute params.frozen?
  end

  def test_context_is_restored_after_the_block
    Dex.with_context(tags: ["vip"]) { nil }
    assert_equal({}, Dex.context)
  end
end
