# frozen_string_literal: true

module Dex
  class Lifecycle
    class Backend
      class Postgres < SQL
        def install_history_field(model, column)
          col = model.columns_hash[column.to_s]
          unless col
            raise ArgumentError,
              "Dex::Lifecycle requires a history column #{column.inspect} on #{model.name}. " \
                "Add it with: add_column :#{model.table_name}, :#{column}, :jsonb, default: []"
          end

          sql_type = (col.sql_type || "").downcase
          unless sql_type.include?("jsonb")
            raise ArgumentError,
              "Dex::Lifecycle history column #{model.name}.#{column} must be jsonb, got " \
                "#{sql_type.inspect}. Plain json lacks the || append and @> containment operators " \
                "the lifecycle uses. Migrate the column: change_column :#{model.table_name}, " \
                ":#{column}, :jsonb"
          end

          reject_serialized_history!(model, column)
        end

        def update_all_attrs(state_column, to_state, history_column, entry)
          attrs = { state_column => to_state.to_s }
          if history_column
            json_lit = quote(JSON.generate([entry]))
            attrs[history_column] = ::Arel.sql(
              "COALESCE(#{history_column}, '[]'::jsonb) || #{json_lit}::jsonb"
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

          scope.where("#{scope.klass.table_name}.#{column} @> ?::jsonb", JSON.generate([fragment]))
        end
      end
    end
  end
end
