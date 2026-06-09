# frozen_string_literal: true

require_relative "../test_helper"

class LifecycleStagingTest < Minitest::Test
  def setup
    setup_lifecycle_database
    define_lifecycle_model(:LcPost, table_name: :lifecycle_items)

    @trail = []
    trail = @trail

    define_lifecycle(:PostLifecycle) do
      model ::LcPost
      history :transitions

      state :draft, initial: true
      state :pending
      state :confirmed

      transition :submit, from: :draft, to: :pending
      transition :confirm, from: :pending, to: :confirmed

      before(:submit) { trail << :before_submit }
      after(:submit) { trail << :after_submit }
      after(:confirm) { trail << :after_confirm }
    end

    ::LcPost.include(::PostLifecycle.mixin)
  end

  def test_stage_mutates_state_in_memory
    post = ::LcPost.create!
    post.lifecycle.stage.submit!
    assert_equal "pending", post.state
    # DB is unchanged: reloading reverts to "draft"
    post.reload
    assert_equal "draft", post.state
  end

  def test_stage_does_not_fire_after_callback
    @trail.clear
    post = ::LcPost.create!
    post.lifecycle.stage.submit!
    assert_includes @trail, :before_submit
    refute_includes @trail, :after_submit
  end

  def test_staged_returns_true
    post = ::LcPost.create!
    post.lifecycle.stage.submit!
    assert post.lifecycle.staged?
    assert_equal [:submit], post.lifecycle.staged_transitions
  end

  def test_save_flushes_after_callbacks
    post = ::LcPost.create!
    post.lifecycle.stage.submit!
    @trail.clear
    post.save!
    assert_includes @trail, :after_submit
    refute post.lifecycle.staged?
  end

  def test_chained_stages
    post = ::LcPost.create!
    post.lifecycle.stage.submit!
    post.lifecycle.stage.confirm!
    assert_equal "confirmed", post.state
    assert_equal [:submit, :confirm], post.lifecycle.staged_transitions

    @trail.clear
    post.save!
    # after callbacks fire in stage order
    assert_equal [:after_submit, :after_confirm], @trail.select { |t| [:after_submit, :after_confirm].include?(t) }
  end

  def test_unstage_clears_changes
    post = ::LcPost.create!
    post.lifecycle.stage.submit!
    assert_equal "pending", post.state
    post.lifecycle.unstage!
    assert_equal "draft", post.state
    refute post.lifecycle.staged?
  end

  def test_stage_safe_mode_returns_ok
    post = ::LcPost.create!
    result = post.lifecycle.stage.submit
    assert result.ok?
    assert_equal "pending", result.value
  end

  def test_stage_safe_mode_returns_err_on_invalid
    post = ::LcPost.create!(state: "pending")
    result = post.lifecycle.stage.submit
    assert result.error?
    assert_equal :invalid_transition, result.error.code
  end

  def test_stage_has_no_can_form
    post = ::LcPost.create!
    err = assert_raises(NoMethodError) { post.lifecycle.stage.can_submit? }
    assert_match(/guard checks don't stage anything/, err.message)
    assert_match(/record\.lifecycle\.can_submit\?/, err.message)
  end

  def test_stage_rejects_unknown_keywords
    post = ::LcPost.create!
    err = assert_raises(ArgumentError) { post.lifecycle.stage.submit!(metta: {}) }
    assert_match(/accepts only the meta: keyword/, err.message)
  end

  def test_mixed_hard_and_staged_flushes_all
    post = ::LcPost.create!
    post.lifecycle.stage.submit!
    @trail.clear
    post.lifecycle.confirm!
    after_entries = @trail.select { |t| [:after_submit, :after_confirm].include?(t) }
    assert_equal [:after_submit, :after_confirm], after_entries
  end

  def test_staged_history_flushed_on_save
    post = ::LcPost.create!
    post.lifecycle.stage.submit!
    assert_equal 1, post.lifecycle.history.size
    post.save!
    post.reload
    assert_equal 1, post.lifecycle.history.size
    assert_equal "submit", post.lifecycle.history.last.via
  end

  def test_staged_transitions_fire_in_stage_order
    post = ::LcPost.create!
    post.lifecycle.stage.submit!
    post.lifecycle.stage.confirm!
    @trail.clear
    post.save!
    after_entries = @trail.select { |t| [:after_submit, :after_confirm].include?(t) }
    assert_equal [:after_submit, :after_confirm], after_entries
  end

  def test_new_record_chained_stages_insert
    post = ::LcPost.new
    post.lifecycle.stage.submit!
    post.lifecycle.stage.confirm!
    post.save!
    post.reload
    assert_equal "confirmed", post.state
    assert_equal ["submit", "confirm"], post.lifecycle.history.map(&:via)
  end
end
