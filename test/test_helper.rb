# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "dexkit"

require "minitest/autorun"

require "active_job"
require "active_job/test_helper"
ActiveJob::Base.queue_adapter = :test
ActiveJob::Base.logger = nil

require "active_record"
ActiveRecord::Base.logger = nil

require_relative "support/mongoid_warnings"

# Load test support files
require_relative "support/temporary_constants"
require_relative "support/operation_helpers"
require_relative "support/database_helpers"
require_relative "support/event_helpers"
require_relative "support/form_helpers"
require_relative "support/query_helpers"
require_relative "support/func_helpers"
require_relative "support/kiosk_helpers"
require_relative "support/webhook_helpers"
require_relative "support/mongoid_helpers"

# Include helpers in all test cases
class Minitest::Test
  include OperationHelpers
  include DatabaseHelpers
  include EventHelpers
  include FormHelpers
  include QueryHelpers
  include FuncHelpers
  include KioskHelpers
  include WebhookHelpers
  include MongoidHelpers

  # Every test starts from a fresh, default configuration; tests set what
  # they need and never restore.
  def before_setup
    Dex.instance_variable_set(:@configuration, Dex::Configuration.new)
    Dex::Trace.clear!
    Fiber[Dex::Identity::FIBER_KEY] = nil
    super
  end
end
