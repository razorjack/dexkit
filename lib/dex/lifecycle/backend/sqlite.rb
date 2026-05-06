# frozen_string_literal: true

module Dex
  class Lifecycle
    class Backend
      class SQLite < Backend
        def install_state_field(model, column, initial_state)
          return if model.columns_hash.key?(column.to_s) && model.attribute_types[column.to_s]

          # Column is expected from migration; we only install a model-level default
          # for the case where the DB default is missing.
          model.attribute column, :string, default: initial_state.to_s
        end

        def install_history_field(model, column)
          col = model.columns_hash[column.to_s]
          unless col
            raise ArgumentError,
              "Dex::Lifecycle requires a history column #{column.inspect} on #{model.name}. " \
                "Add it with: add_column :#{model.table_name}, :#{column}, :json, default: []"
          end

          sql_type = (col.sql_type || "").downcase
          allowed = sql_type.include?("json") || sql_type.include?("text")
          unless allowed
            raise ArgumentError,
              "Dex::Lifecycle history column #{model.name}.#{column} must be json or text, got #{sql_type.inspect}."
          end

          # AR maps :json to TEXT on SQLite and installs a JSON attribute type.
          # If the user mapped it as text, we must add the JSON attribute type
          # ourselves so reads/writes round-trip.
          unless model.attribute_types[column.to_s].is_a?(::ActiveRecord::Type::Json)
            model.attribute column, :json, default: []
          end
        end

        def install_flush_hooks(model)
          model.after_commit :_dex_lifecycle_flush_staged
          model.after_rollback :_dex_lifecycle_clear_staged
        end

        def install_seed_hook(_model, _column, _initial_state)
          # Handled by Mixin with after_create
        end

        def bulk_update_attrs(state_column, to_state, history_column, entry)
          attrs = { state_column => to_state.to_s }
          if history_column
            json_lit = ::ActiveRecord::Base.connection.quote(JSON.generate(entry))
            attrs[history_column] = ::Arel.sql(
              "json_insert(COALESCE(#{history_column}, '[]'), '$[#]', json(#{json_lit}))"
            )
          end
          attrs
        end

        def history_contains_fragment(scope, column, conditions)
          where_sqls = []
          bindings = []

          conditions.each do |key, value|
            if key == :meta
              value.each do |mk, mv|
                where_sqls << "json_extract(value, '$.meta.#{mk}') = ?"
                bindings << mv
              end
            else
              where_sqls << "json_extract(value, '$.#{key}') = ?"
              bindings << value.to_s
            end
          end

          sql = "EXISTS (SELECT 1 FROM json_each(#{scope.klass.table_name}.#{column}) WHERE " +
            where_sqls.join(" AND ") + ")"

          scope.where(sql, *bindings)
        end

        def locking_enabled?
          @model_class.respond_to?(:locking_enabled?) && @model_class.locking_enabled?
        end

        def concurrent_save_error?(error)
          defined?(::ActiveRecord::StaleObjectError) && error.is_a?(::ActiveRecord::StaleObjectError)
        end
      end
    end
  end
end
