# frozen_string_literal: true

module FuncHelpers
  include TemporaryConstants

  def teardown
    _deregister_tracked(:func, Dex::Func)
    _cleanup_tracked_constants(:func)
    super
  end

  def define_func(name, parent: Dex::Func, &block)
    _track_constant(:func, name, Class.new(parent, &block))
  end

  def build_func(parent: Dex::Func, &block)
    Class.new(parent, &block)
  end
end
