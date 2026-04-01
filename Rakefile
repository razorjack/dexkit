# frozen_string_literal: true

require "bundler/gem_tasks"
require "minitest/test_task"

Minitest::TestTask.create

require "rubocop/rake_task"

RuboCop::RakeTask.new

namespace :lockfiles do
  desc "Refresh committed Ruby lockfiles"
  task :refresh do
    script = File.expand_path("bin/refresh-lockfiles", __dir__)
    success = Bundler.with_unbundled_env { system(script) }
    abort "Failed to refresh #{script}" unless success
  end
end

task refresh_lockfiles: "lockfiles:refresh"

task default: %i[test rubocop]
