# frozen_string_literal: true

module KioskHelpers
  include TemporaryConstants

  def teardown
    _cleanup_tracked_constants(:kiosk)
    super
  end

  def define_kiosk(name, parent: Dex::Kiosk, &block)
    _track_constant(:kiosk, name, Class.new(parent, &block))
  end

  def build_kiosk(parent: Dex::Kiosk, &block)
    Class.new(parent, &block)
  end
end
