# frozen_string_literal: true

module Dex
  class Lifecycle
    class Backend
      # Shared behavior for the ActiveRecord adapters (SQLite, Postgres,
      # MySQL). Subclasses own only what genuinely differs: history column
      # requirements and the JSON append/containment SQL.
      class SQL < Backend
        def install_state_field(model, column, initial_state)
          unless model.columns_hash.key?(column.to_s)
            raise ArgumentError,
              "Dex::Lifecycle requires a state column #{column.inspect} on #{model.name}. " \
                "Add it with: add_column :#{model.table_name}, :#{column}, :string, " \
                "default: #{initial_state.to_s.inspect}, null: false"
          end

          # Model-level default so `Model.new` carries the initial state even
          # when the DB column has no default.
          model.attribute column, :string, default: initial_state.to_s
        end

        def install_flush_hooks(model)
          model.after_commit :_dex_lifecycle_flush_staged
          model.after_rollback :_dex_lifecycle_clear_staged
        end

        def restore_columns(record, columns)
          record.restore_attributes(columns.map(&:to_s))
        end

        def concurrent_save_error?(error)
          defined?(::ActiveRecord::StaleObjectError) && error.is_a?(::ActiveRecord::StaleObjectError)
        end

        private

        def quote(value)
          @model_class.connection.quote(value)
        end

        # A `serialize` coder on a JSON-typed column would encode every entry
        # twice -- once by the coder, once by the column type.
        def reject_serialized_history!(model, column)
          type = model.attribute_types[column.to_s]
          return unless defined?(::ActiveRecord::Type::Serialized) && type.is_a?(::ActiveRecord::Type::Serialized)

          raise ArgumentError,
            "Dex::Lifecycle history column #{model.name}.#{column} has `serialize` declared on it. " \
              "The lifecycle manages JSON (de)serialization itself; a serialize coder would " \
              "double-encode every entry. Remove the serialize declaration."
        end
      end
    end
  end
end
