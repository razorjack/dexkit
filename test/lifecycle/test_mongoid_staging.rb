# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleMongoidStagingTest < Minitest::Test
  def setup
    setup_mongoid_lifecycle_database
    define_mongoid_lifecycle_model(:McPost) do
      field :name, type: String
      validates :name, presence: true
    end

    @trail = []
    trail = @trail

    define_lifecycle(:McPostLifecycle) do
      model ::McPost
      history :transitions

      state :draft, initial: true
      state :pending
      state :confirmed

      transition :submit, from: :draft, to: :pending
      transition :confirm, from: :pending, to: :confirmed

      after(:submit) { trail << :after_submit }
      after(:confirm) { trail << :after_confirm }
    end

    ::McPost.include(::McPostLifecycle.mixin)
    ::McPost.delete_all
  end

  def test_stage_mutates_in_memory_only
    post = ::McPost.create!(name: "x")
    post.lifecycle.stage.submit!
    assert_equal "pending", post.state
    assert_equal "draft", post.reload.state
  end

  def test_save_flushes_after_callbacks
    post = ::McPost.create!(name: "x")
    post.lifecycle.stage.submit!
    @trail.clear
    post.save!
    assert_equal [:after_submit], @trail
    refute post.lifecycle.staged?
  end

  def test_chained_stages_insert_once
    post = ::McPost.new(name: "x")
    post.lifecycle.stage.submit!
    post.lifecycle.stage.confirm!
    post.save!

    post.reload
    assert_equal "confirmed", post.state
    assert_equal ["submit", "confirm"], post.lifecycle.history.map(&:via)
    assert_equal [:after_submit, :after_confirm], @trail
  end

  def test_unstage_restores_attributes
    post = ::McPost.create!(name: "x")
    post.lifecycle.stage.submit!
    assert_equal "pending", post.state

    post.lifecycle.unstage!
    assert_equal "draft", post.state
    assert_empty post.lifecycle.history
    refute post.lifecycle.staged?
  end

  def test_validation_failure_keeps_staged_for_retry
    post = ::McPost.create!(name: "x")
    post.lifecycle.stage.submit!
    post.name = nil
    @trail.clear

    refute post.save
    assert post.lifecycle.staged?, "validation failure is not a flush boundary"
    assert_empty @trail

    post.name = "fixed"
    post.save!
    assert_equal [:after_submit], @trail
    assert_equal "pending", post.reload.state
  end

  def test_reload_clears_staged
    post = ::McPost.create!(name: "x")
    post.lifecycle.stage.submit!
    post.reload
    refute post.lifecycle.staged?
    assert_equal "draft", post.state
  end
end
