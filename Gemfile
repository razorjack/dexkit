# frozen_string_literal: true

source "https://rubygems.org"

gemspec

gem "rake", "~> 13.0"
gem "minitest", "~> 5.16"
gem "standard", "~> 1.0"
gem "rubocop-md", "~> 2.0"

# Async operations and Rails integration
gem "activejob", ">= 6.1"
gem "activesupport", ">= 6.1"
gem "actionpack", ">= 6.1"
gem "activerecord", ">= 6.1"
gem "sqlite3", ">= 2.1"

# Mongoid 9 requires ostruct, a bundled gem since Ruby 3.5
gem "mongoid", ">= 8.0"
gem "ostruct"

# Authorization bridge adapters are integration-tested against the real gems
gem "pundit", "~> 2.3"
gem "action_policy", "~> 0.7"

# Exercise the published recipes with their actual adapters and provider SDKs.
gem "pg"
gem "stripe"
gem "twilio-ruby"
gem "with_advisory_lock", "~> 5.3"
