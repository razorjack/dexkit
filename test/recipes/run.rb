# frozen_string_literal: true

require_relative "changes"
require_relative "postgres"

RecipeChanges.check!

# Register cleanup before Minitest installs its at_exit runner.
postgres = RecipePostgres.connection_config
fixtures = Dir.mktmpdir("dexkit-recipes")
at_exit { FileUtils.remove_entry(fixtures) }

require "test_helper"
require "active_support/test_case"
require_relative "apps"

module RecipeApps
  module Isolation
    def webhook_fixture_path = FIXTURES

    def skip(*) = flunk("Recipe tests cannot be skipped")

    def before_setup
      super
      Dex.configuration.webhook_store = Dex::Webhook::Store::Memory.new
      ActiveRecord::Base.connection.begin_transaction(joinable: false)
    end

    def after_teardown
      ActiveRecord::Base.connection.rollback_transaction
      ActiveJob::Base.queue_adapter.enqueued_jobs.clear
      super
      flunk "Recipe tests must make assertions" if passed? && assertions.zero?
    end
  end

  def self.load_page(path)
    recipe = Recipe.new(path)
    name = File.basename(path, ".md").tr("-", "_").camelize
    app = if path.start_with?("webhook/")
      self
    elsif const_defined?(name, false)
      const_get(name, false)
    else
      const_set(name, Module.new)
    end
    app.const_set(:ApplicationRecord, ApplicationRecord) unless app.const_defined?(:ApplicationRecord, false)
    recipe.snippets.each do |key, snippet|
      case key
      when "schema"
        ActiveRecord::Base.connection.instance_eval(snippet.code, snippet.path, snippet.line)
      when "fixture"
        file = File.read(snippet.path)[%r{test/fixtures/webhooks/([\w/-]+\.raw)}, 1]
        raise "#{path}: document the fixture path" unless file

        target = File.join(FIXTURES, file)
        FileUtils.mkdir_p(File.dirname(target))
        File.binwrite(target, snippet.code.chomp)
      when "test"
        before = Minitest::Runnable.runnables.dup
        snippet.evaluate(app)
        tests = Minitest::Runnable.runnables - before
        if tests.empty? || tests.any? { |klass| klass.public_instance_methods(false).grep(/^test_/).empty? }
          raise "#{path}: define a Minitest class with runnable tests"
        end
        tests.each do |klass|
          klass.prepend(app::Cleanup) if app.const_defined?(:Cleanup, false)
          klass.prepend(Isolation)
        end
      else
        snippet.evaluate(app)
      end
    end
  end
end

RecipeApps::FIXTURES = fixtures
ActiveRecord::Base.establish_connection(postgres)
connection = ActiveRecord::Base.connection
connection.begin_transaction(joinable: false)
Minitest.after_run { connection.rollback_transaction }
connection.execute("CREATE SCHEMA dexkit_recipes_#{Process.pid}")
connection.execute("SET LOCAL search_path TO dexkit_recipes_#{Process.pid}, public")
connection.execute("SET LOCAL default_text_search_config TO 'english'")
connection.enable_extension("unaccent")
connection.create_table(:customers) { |t| t.string :name }
connection.create_table(:orders) { |t| t.references :customer }
connection.create_table(:line_items) do |t|
  t.references :order
  t.string :sku
end
connection.create_table(:employees) { |t| t.string :name }
connection.create_table(:products) do |t|
  t.string :name
  t.string :category
  t.virtual :search_vector, type: :tsvector, as: "to_tsvector('english', name)", stored: true
end

uri = ENV.fetch("DEX_MONGODB_URI", "mongodb://127.0.0.1:27017/dexkit_recipes")
Mongoid::Config.load_configuration(clients: { default: { uri: uri } })
Recipe.paths.each { |path| RecipeApps.load_page(path) }
