# frozen_string_literal: true

module Dex
  class Railtie < Rails::Railtie
    rake_tasks do
      namespace :dex do
        desc "Export contracts (FORMAT=hash|json_schema SECTION=operations|funcs|events|handlers|webhooks FILE=path)"
        task export: :environment do
          Rails.application.eager_load!

          format = (ENV["FORMAT"] || "hash").to_sym
          section = ENV["SECTION"] || "operations"
          file = ENV["FILE"]

          data = case section
          when "operations" then Dex::Operation.export(format: format)
          when "funcs" then Dex::Func.export(format: format)
          when "events" then Dex::Event.export(format: format)
          when "handlers"
            if format != :hash
              raise "Handlers only support FORMAT=hash (got #{format})"
            end

            Dex::Event::Handler.export(format: format)
          when "webhooks" then Dex::Webhook.export(format: format)
          else
            raise "Unknown SECTION=#{section}. Known: operations, funcs, events, handlers, webhooks"
          end

          json = JSON.pretty_generate(data)

          if file
            File.write(file, json)
            puts "Wrote #{data.size} #{section} to #{file}"
          else
            puts json
          end
        end

        namespace :webhooks do
          desc "Re-drive abandoned webhook deliveries (expired leases, due retries)"
          task recover: :environment do
            stats = Dex::Webhook.recover
            puts "webhooks:recover re-enqueued=#{stats[:reenqueued]} rerun=#{stats[:rerun]} " \
              "abandoned=#{stats[:abandoned]} skipped=#{stats[:skipped]}"
          end

          desc "Prune terminal webhook deliveries past their retention windows"
          task prune: :environment do
            stats = Dex::Webhook.prune
            puts "webhooks:prune completed=#{stats[:completed]} abandoned=#{stats[:abandoned]}"
          end
        end

        desc "List the LLM guides shipped with dexkit, with their paths and sizes"
        task :guides do
          require_relative "guides"

          puts Dex::Guides.index
        end
      end
    end
  end
end
