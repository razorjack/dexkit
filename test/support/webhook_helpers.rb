# frozen_string_literal: true

require "stringio"

module WebhookHelpers
  include TemporaryConstants

  def teardown
    _deregister_tracked(:webhook, Dex::Webhook)
    _cleanup_tracked_constants(:webhook)
    Dex::Webhook.reset_routing!
    Dex::Trace.clear!
    super
  end

  def define_webhook(name, parent: Dex::Webhook, &block)
    _track_constant(:webhook, name, Class.new(parent, &block))
  end

  def build_webhook(parent: Dex::Webhook, &block)
    Class.new(parent, &block)
  end

  # A Rack env for a webhook POST. body: raw bytes; headers: HTTP header
  # name => value pairs ("Stripe-Signature" => "sig").
  def webhook_env(body: "{}", headers: {}, path: "/webhooks/test", query: nil,
    content_type: "application/json", scheme: "https", host: "app.example.com")
    env = {
      "REQUEST_METHOD" => "POST",
      "SCRIPT_NAME" => "",
      "PATH_INFO" => path,
      "QUERY_STRING" => query.to_s,
      "SERVER_NAME" => host,
      "SERVER_PORT" => (scheme == "https") ? "443" : "80",
      "HTTP_HOST" => host,
      "rack.url_scheme" => scheme,
      "rack.input" => StringIO.new(body.dup.force_encoding(Encoding::BINARY)),
      "CONTENT_TYPE" => content_type,
      "CONTENT_LENGTH" => body.bytesize.to_s
    }
    headers.each { |key, value| env["HTTP_#{key.to_s.upcase.tr("-", "_")}"] = value }
    env
  end

  def webhook_request(owner: nil, **options)
    Dex::Webhook::Request.from(webhook_env(**options), owner: owner)
  end

  # In-memory SQLite delivery store mirroring the generator's migration.
  def setup_webhook_database
    ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")

    ActiveRecord::Schema.define do
      suppress_messages do
        create_table :webhook_deliveries, force: true do |t|
          t.string :key, null: false
          t.string :external_id
          t.string :source
          t.string :webhook_class
          t.string :route_value
          t.string :status, null: false
          t.string :claim_token, null: false
          t.datetime :lease_until, precision: 6
          t.integer :attempts, null: false, default: 0
          t.datetime :next_retry_at, precision: 6
          t.json :snapshot
          t.string :code
          t.string :error_class
          t.text :error_message
          t.datetime :received_at, precision: 6
          t.datetime :terminal_at, precision: 6
          t.timestamps

          t.index :key, unique: true
          t.index [:status, :lease_until]
          t.index [:status, :next_retry_at]
          t.index [:status, :terminal_at]
        end
      end
    end

    unless defined?(WebhookDeliveryRecord)
      Object.const_set(:WebhookDeliveryRecord, Class.new(ActiveRecord::Base) do
        self.table_name = "webhook_deliveries"
      end)
    end
  end

  def with_webhook_store(store_class = nil)
    setup_webhook_database unless store_class
    Dex.configure { |c| c.webhook_store = store_class || WebhookDeliveryRecord }
    yield
  ensure
    Dex.configure { |c| c.webhook_store = nil }
  end
end
