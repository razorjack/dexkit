# frozen_string_literal: true

module Dex
  class Lifecycle
    class Backend
      class MySQL < Backend
        def install_state_field(model, column, initial_state)
          return if model.columns_hash.key?(column.to_s)

          raise ArgumentError,
            "Dex::Lifecycle requires a state column #{column.inspect} on #{model.name}. " \
              "Add it with: add_column :#{model.table_name}, :#{column}, :string, " \
              "default: #{initial_state.to_s.inspect}, null: false"
        end

        def install_history_field(model, column)
          col = model.columns_hash[column.to_s]
          unless col
            raise ArgumentError,
              "Dex::Lifecycle requires a history column #{column.inspect} on #{model.name}. " \
                "Add it with: add_column :#{model.table_name}, :#{column}, :json"
          end

          sql_type = (col.sql_type || "").downcase
          unless sql_type.include?("json")
            raise ArgumentError,
              "Dex::Lifecycle history column #{model.name}.#{column} must be json, got #{sql_type.inspect}."
          end
        end

        def install_flush_hooks(model)
          model.after_commit :_dex_lifecycle_flush_staged
          model.after_rollback :_dex_lifecycle_clear_staged
        end

        def update_all_attrs(state_column, to_state, history_column, entry)
          attrs = { state_column => to_state.to_s }
          if history_column
            json_lit = ::ActiveRecord::Base.connection.quote(JSON.generate(entry))
            attrs[history_column] = ::Arel.sql(
              "JSON_ARRAY_APPEND(COALESCE(#{history_column}, JSON_ARRAY()), '$', CAST(#{json_lit} AS JSON))"
            )
          end
          attrs
        end

        def history_contains_fragment(scope, column, conditions)
          validate_history_contains_conditions!(conditions)

          fragment = conditions.each_with_object({}) do |(key, value), h|
            if key == :meta
              h["meta"] = value.each_with_object({}) { |(mk, mv), mh| mh[mk.to_s] = mv }
            else
              h[key.to_s] = value.to_s
            end
          end

          json_lit = ::ActiveRecord::Base.connection.quote(JSON.generate(fragment))
          scope.where("JSON_CONTAINS(#{scope.klass.table_name}.#{column}, #{json_lit}, '$')")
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
