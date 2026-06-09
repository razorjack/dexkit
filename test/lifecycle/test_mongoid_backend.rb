# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleMongoidBackendTest < Minitest::Test
  def setup
    setup_mongoid_lifecycle_database
    define_mongoid_lifecycle_model(:McOrder)
    define_lifecycle(:McOrderLifecycle) do
      model ::McOrder
      history :transitions

      state :draft, initial: true
      state :pending
      state :cancelled

      transition :submit, from: :draft, to: :pending
      transition :cancel, from: [:draft, :pending], to: :cancelled
    end

    ::McOrder.include(::McOrderLifecycle.mixin)
    ::McOrder.delete_all
  end

  def test_mongoid_backend_detected
    assert_instance_of Dex::Lifecycle::Backend::Mongoid, ::McOrderLifecycle._backend
  end

  def test_fields_installed_by_mixin
    assert ::McOrder.fields.key?("state")
    assert ::McOrder.fields.key?("transitions")
    assert_equal "draft", ::McOrder.new.state
    assert_equal [], ::McOrder.new.transitions
  end

  def test_update_attrs_for_returns_operator_hash
    attrs = ::McOrderLifecycle.update_attrs_for(:submit)
    assert_equal "pending", attrs["$set"]["state"]
    assert_equal "pending", attrs["$push"]["transitions"]["state"]
    assert_equal "submit", attrs["$push"]["transitions"]["via"]
  end

  def test_update_attrs_for_usable_with_update_all
    2.times { ::McOrder.create! }

    ::McOrder.where(state: "draft").update_all(
      ::McOrderLifecycle.update_attrs_for(:submit, meta: { reason: "auto" })
    )

    ::McOrder.all.each do |order|
      assert_equal "pending", order.state
      entry = order.lifecycle.history.last
      assert_equal "pending", entry.state
      assert_equal "submit", entry.via
      assert_equal "auto", entry.meta["reason"]
    end
  end

  def test_history_contains_uses_elem_match
    selector = ::McOrder.history_contains(state: "pending").selector
    assert_equal({ "transitions" => { "$elemMatch" => { "state" => "pending" } } }, selector)
  end
end
