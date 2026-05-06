# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleBackendSQLiteTest < Minitest::Test
  def setup
    setup_lifecycle_database
    define_lifecycle_model(:LcOrder, table_name: :lifecycle_items)
    define_lifecycle(:OrderLifecycle) do
      model ::LcOrder
      history :transitions

      state :draft, initial: true
      state :pending
      transition :submit, from: :draft, to: :pending
    end

    ::LcOrder.include(::OrderLifecycle.mixin)
  end

  def test_sqlite_backend_detected
    backend = ::OrderLifecycle._backend
    assert_instance_of Dex::Lifecycle::Backend::SQLite, backend
  end

  def test_bulk_update_uses_json_insert
    attrs = ::OrderLifecycle.update_attrs_for(:submit)
    assert_match(/json_insert/, attrs[:transitions].to_s)
  end

  def test_history_contains_uses_json_each
    sql = ::LcOrder.history_contains(state: "pending").to_sql
    assert_match(/json_each/, sql)
  end
end
