# frozen_string_literal: true

module LifecycleHelpers
  include TemporaryConstants

  def teardown
    _deregister_tracked(:lifecycle, Dex::Lifecycle)
    _cleanup_tracked_constants(:lifecycle)
    _cleanup_tracked_constants(:lifecycle_model)
    super
  end

  # Build an anonymous Lifecycle subclass (no constant tracking).
  def build_lifecycle(&block)
    Class.new(Dex::Lifecycle, &block)
  end

  def define_lifecycle(name, &block)
    _track_constant(:lifecycle, name, Class.new(Dex::Lifecycle, &block))
  end

  def define_lifecycle_model(name, table_name: nil, &block)
    klass = Class.new(ActiveRecord::Base, &block)
    klass.table_name = table_name if table_name
    _track_constant(:lifecycle_model, name, klass)
  end

  # Fresh Mongoid model per test -- a model has exactly one lifecycle, so
  # tests cannot share a global model constant.
  def define_mongoid_lifecycle_model(name, collection: "lifecycle_mongo_items", &block)
    klass = Class.new do
      include ::Mongoid::Document

      store_in collection: collection
    end
    klass.class_eval(&block) if block
    _track_constant(:lifecycle_model, name, klass)
  end

  # Set up a default SQLite in-memory database with a lifecycle_items table
  # carrying state + transitions columns.
  def setup_lifecycle_database(table: :lifecycle_items, extras: {})
    ActiveRecord::Base.establish_connection(
      adapter: "sqlite3",
      database: ":memory:"
    )

    ActiveRecord::Schema.define do
      suppress_messages do
        create_table table, force: true do |t|
          t.string :state, default: "draft", null: false
          t.json :transitions, default: []
          t.integer :lock_version, default: 0, null: false
          extras.each { |name, type| t.send(type, name) }
          t.timestamps
        end
      end
    end
  end
end
