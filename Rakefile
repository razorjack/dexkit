# frozen_string_literal: true

require "bundler/gem_tasks"
require "minitest/test_task"

# Tests that need a live MongoDB. They skip themselves unless
# DEX_MONGOID_TESTS=1, so keep them out of the default run rather than
# reporting skips on every `rake test`.
MONGODB_TESTS = %w[
  test/query/test_mongoid_backend.rb
  test/webhook/test_mongoid_store.rb
].freeze

# Everything that exercises Mongoid, with or without a server.
MONGOID_TESTS = (MONGODB_TESTS + %w[
  test/form/test_mongoid_uniqueness.rb
  test/query/test_mongoid_scope_normalization.rb
]).freeze

# Subprocess-per-test probes of booting without ActiveRecord (DEX_PROBE_TESTS=1).
PROBE_TESTS = %w[test/mongoid_only/test_*.rb].freeze

Minitest::TestTask.create(:test) do |t|
  files = Dir["test/**/test_*.rb"]
  files -= Dir[*MONGODB_TESTS] unless ENV["DEX_MONGOID_TESTS"] == "1"
  files -= Dir[*PROBE_TESTS] unless ENV["DEX_PROBE_TESTS"] == "1"
  t.test_globs = files
end

namespace :test do
  desc "Run the Minitest examples published in the recipe pages"
  task :recipes do
    ruby "-w", "-Itest", "test/recipes/run.rb"
  end

  Minitest::TestTask.create(:mongoid) { |t| t.test_globs = MONGOID_TESTS }
  task(:mongoid_flag) { ENV["DEX_MONGOID_TESTS"] = "1" }
  task mongoid: :mongoid_flag

  Minitest::TestTask.create(:probe) { |t| t.test_globs = PROBE_TESTS }
  task(:probe_flag) { ENV["DEX_PROBE_TESTS"] = "1" }
  task probe: :probe_flag
end

# Absent under gemfiles/mongoid_no_ar.gemfile, which only runs test:probe.
begin
  require "rubocop/rake_task"
  RuboCop::RakeTask.new
rescue LoadError
  nil
end

namespace :lockfiles do
  desc "Refresh committed Ruby lockfiles"
  task :refresh do
    script = File.expand_path("bin/refresh-lockfiles", __dir__)
    success = Bundler.with_unbundled_env { system(script) }
    abort "Failed to refresh #{script}" unless success
  end
end

task default: %i[test rubocop]
