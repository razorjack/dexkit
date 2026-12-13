# frozen_string_literal: true

require "test_helper"

class TestFuncExport < Minitest::Test
  # --- description ---

  def test_description_returns_nil_by_default
    func = build_func { def perform = "ok" }
    assert_nil func.description
  end

  def test_description_stores_and_returns_text
    func = build_func do
      description "Calculates shipping cost"
      def perform = "ok"
    end
    assert_equal "Calculates shipping cost", func.description
  end

  def test_description_requires_string
    assert_raises(ArgumentError) { build_func { description 42 } }
  end

  def test_description_inherited
    parent = build_func do
      description "Parent"
      def perform = "ok"
    end
    child = Class.new(parent)
    assert_equal "Parent", child.description
  end

  def test_description_not_inherited_from_base
    assert_nil Dex::Func.description
  end

  # --- contract ---

  def test_contract_returns_params_success_errors
    func = build_func do
      prop :x, Integer
      success String
      error :fail
      def perform = "ok"
    end

    c = func.contract
    assert_instance_of Dex::Func::Contract, c
    assert_equal({ x: Integer }, c.params)
    assert_equal String, c.success
    assert_equal [:fail], c.errors
  end

  def test_contract_defaults
    func = build_func { def perform = "ok" }
    c = func.contract
    assert_equal({}, c.params)
    assert_nil c.success
    assert_equal [], c.errors
  end

  # --- contract.to_h ---

  def test_to_h_includes_name
    define_func(:ExportFunc) { def perform = "ok" }
    h = ExportFunc.contract.to_h
    assert_equal "ExportFunc", h[:name]
  end

  def test_to_h_includes_description
    func = build_func do
      description "Test func"
      def perform = "ok"
    end
    h = func.contract.to_h
    assert_equal "Test func", h[:description]
  end

  def test_to_h_omits_description_when_nil
    func = build_func { def perform = "ok" }
    refute func.contract.to_h.key?(:description)
  end

  def test_to_h_serializes_params
    func = build_func do
      prop :name, String, desc: "The name"
      prop :count, Integer
      def perform = "ok"
    end
    h = func.contract.to_h
    assert_equal "String", h[:params][:name][:type]
    assert h[:params][:name][:required]
    assert_equal "The name", h[:params][:name][:desc]
    assert_equal "Integer", h[:params][:count][:type]
  end

  def test_to_h_serializes_success_type
    func = build_func do
      success String
      def perform = "ok"
    end
    assert_equal "String", func.contract.to_h[:success]
  end

  def test_to_h_omits_success_when_nil
    func = build_func { def perform = "ok" }
    refute func.contract.to_h.key?(:success)
  end

  def test_to_h_serializes_errors
    func = build_func do
      error :not_found, :forbidden
      def perform = "ok"
    end
    assert_equal %i[not_found forbidden], func.contract.to_h[:errors]
  end

  def test_to_h_omits_errors_when_empty
    func = build_func { def perform = "ok" }
    refute func.contract.to_h.key?(:errors)
  end

  def test_to_h_has_no_pipeline_or_settings
    func = build_func { def perform = "ok" }
    h = func.contract.to_h
    refute h.key?(:pipeline)
    refute h.key?(:settings)
  end

  def test_to_h_has_no_guards
    func = build_func { def perform = "ok" }
    refute func.contract.to_h.key?(:guards)
  end

  def test_to_h_includes_context
    func = build_func do
      prop :user, String
      context user: :current_user
      def perform = "ok"
    end
    assert_equal({ user: :current_user }, func.contract.to_h[:context])
  end

  # --- contract.to_json_schema ---

  def test_json_schema_default_params
    func = build_func do
      prop :name, String
      prop :count, Integer
      def perform = "ok"
    end
    schema = func.contract.to_json_schema
    assert_equal "https://json-schema.org/draft/2020-12/schema", schema[:$schema]
    assert_equal "object", schema[:type]
    assert_equal({ type: "string" }, schema[:properties]["name"])
    assert_equal({ type: "integer" }, schema[:properties]["count"])
    assert_includes schema[:required], "name"
    assert_includes schema[:required], "count"
  end

  def test_json_schema_section_success
    func = build_func do
      success Integer
      def perform = 42
    end
    schema = func.contract.to_json_schema(section: :success)
    assert_equal "integer", schema[:type]
  end

  def test_json_schema_section_errors
    func = build_func do
      error :not_found
      def perform = "ok"
    end
    schema = func.contract.to_json_schema(section: :errors)
    assert schema[:properties].key?("not_found")
  end

  def test_json_schema_section_full
    func = build_func do
      prop :name, String
      success String
      error :fail
      def perform = "ok"
    end
    schema = func.contract.to_json_schema(section: :full)
    assert schema[:properties].key?(:params)
    assert schema[:properties].key?(:success)
    assert schema[:properties].key?(:errors)
    assert_equal "Func contract", schema[:description]
  end

  def test_json_schema_unknown_section_raises
    func = build_func { def perform = "ok" }
    assert_raises(ArgumentError) { func.contract.to_json_schema(section: :bad) }
  end

  # --- registry ---

  def test_registry_tracks_subclasses
    define_func(:RegFunc1) { def perform = "ok" }
    define_func(:RegFunc2) { def perform = "ok" }
    names = Dex::Func.registry.map(&:name)
    assert_includes names, "RegFunc1"
    assert_includes names, "RegFunc2"
  end

  def test_registry_separate_from_operation
    define_func(:FuncOnly) { def perform = "ok" }
    define_operation(:OpOnly) { def perform = "ok" }
    refute Dex::Operation.registry.map(&:name).include?("FuncOnly")
    refute Dex::Func.registry.map(&:name).include?("OpOnly")
  end

  # --- Dex::Func.export ---

  def test_export_hash
    define_func(:ExpFunc) do
      description "Test"
      prop :x, Integer
      def perform = x
    end

    items = Dex::Func.export(format: :hash)
    func_hash = items.find { |h| h[:name] == "ExpFunc" }
    assert func_hash
    assert_equal "Test", func_hash[:description]
    assert_equal "Integer", func_hash[:params][:x][:type]
  end

  def test_export_json_schema
    define_func(:SchemaFunc) do
      prop :x, Integer
      def perform = x
    end

    items = Dex::Func.export(format: :json_schema)
    func_schema = items.find { |s| s[:title] == "SchemaFunc" }
    assert func_schema
  end

  def test_export_unknown_format_raises
    assert_raises(ArgumentError) { Dex::Func.export(format: :xml) }
  end

  def test_contract_containers_are_frozen
    fn = build_func do
      prop :x, Integer
      error :bad
    end

    assert fn.contract.params.frozen?
    assert fn.contract.errors.frozen?
  end
end
