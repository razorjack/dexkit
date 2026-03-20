# frozen_string_literal: true

module DatabaseHelpers
  # Sets up an in-memory SQLite database with necessary tables for testing
  def setup_test_database
    ActiveRecord::Base.establish_connection(
      adapter: "sqlite3",
      database: ":memory:"
    )

    ActiveRecord::Schema.define do
      suppress_messages do
        # Ticket record with all required fields
        create_table :ticket_records, force: true do |t|
          t.string :execution_id, null: false
          t.string :name, null: false
          t.json :params
          t.json :result
          t.string :status, null: false
          t.string :error_code
          t.string :error_message
          t.json :error_details
          t.timestamps

          t.index :execution_id, unique: true
        end

        # Test model for transaction tests
        create_table :test_models, force: true do |t|
          t.string :name, null: false
          t.timestamps
        end
      end
    end

    # Define ActiveRecord models (only if not already defined)
    unless defined?(TicketRecord)
      Object.const_set(:TicketRecord, Class.new(ActiveRecord::Base) do
        before_validation { self.execution_id ||= Dex::Id.generate("op_") }
      end)
    end
    Object.const_set(:TestModel, Class.new(ActiveRecord::Base)) unless defined?(TestModel)
  end
end
