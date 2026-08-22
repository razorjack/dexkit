# frozen_string_literal: true

require "rails/generators"
require "rails/generators/migration"

module Dex
  module Generators
    # bin/rails generate dex:webhook stripe
    #
    # First run: the WebhookDelivery migration + model and the webhooks
    # initializer. Every run: the provider base class with a TODO verify
    # block, its route line, and a first verifier test with a raw fixture
    # placeholder.
    class WebhookGenerator < Rails::Generators::NamedBase
      include Rails::Generators::Migration

      source_root File.expand_path("templates", __dir__)

      desc "Creates the WebhookDelivery store (first run), the webhooks initializer, " \
        "a provider webhook base class, its route, and a first verifier test."

      def self.next_migration_number(dirname)
        if defined?(ActiveRecord::Generators::Base)
          ActiveRecord::Generators::Base.next_migration_number(dirname)
        else
          Time.now.utc.strftime("%Y%m%d%H%M%S")
        end
      end

      def create_store
        return if File.exist?(File.join(destination_root, "app/models/webhook_delivery.rb"))

        if defined?(ActiveRecord::Base)
          migration_template "create_webhook_deliveries.rb.tt",
            "db/migrate/create_webhook_deliveries.rb"
          template "webhook_delivery.rb.tt", "app/models/webhook_delivery.rb"
        elsif defined?(Mongoid::Document)
          template "webhook_delivery_mongoid.rb.tt", "app/models/webhook_delivery.rb"
        end
      end

      def create_initializer
        return if File.exist?(File.join(destination_root, "config/initializers/webhooks.rb"))

        template "initializer.rb.tt", "config/initializers/webhooks.rb"
      end

      def create_provider_base
        template "provider_webhook.rb.tt", "app/webhooks/#{file_name}_webhook.rb"
      end

      def add_route
        route %(post "webhooks/#{file_name}", to: #{class_name}Webhook.endpoint)
      end

      def create_test
        template "webhook_test.rb.tt", "test/webhooks/#{file_name}_webhook_test.rb"
        create_file "test/fixtures/webhooks/#{file_name}/.keep", ""
      end

      private

      def migration_version
        "[#{ActiveRecord::VERSION::STRING.to_f}]"
      end
    end
  end
end
