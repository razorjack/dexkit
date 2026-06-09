# frozen_string_literal: true

module Dex
  class Lifecycle
    class Backend
      class Mongoid < Backend
        def install_state_field(model, column, initial_state)
          return if model.fields.key?(column.to_s)

          model.field column, type: String, default: initial_state.to_s
        end

        def install_history_field(model, column)
          return if model.fields.key?(column.to_s)

          model.field column, type: Array, default: []
        end

        def install_flush_hooks(model)
          model.after_save :_dex_lifecycle_flush_staged
          model.around_save :_dex_lifecycle_clear_staged_around
        end

        def restore_columns(record, columns)
          # Mongoid::Changeable#reset_attribute! restores a dirty field to its
          # persisted value; send bypasses its visibility.
          columns.each { |column| record.send(:reset_attribute!, column.to_s) }
        end

        def update_all_attrs(state_column, to_state, history_column, entry)
          attrs = { "$set" => { state_column.to_s => to_state.to_s } }
          if history_column
            attrs["$push"] = { history_column.to_s => entry }
          end
          attrs
        end

        def history_contains_fragment(scope, column, conditions)
          validate_history_contains_conditions!(conditions)

          match = conditions.each_with_object({}) do |(key, value), h|
            if key == :meta
              value.each { |mk, mv| h["meta.#{mk}"] = mv }
            else
              h[key.to_s] = value.to_s
            end
          end

          scope.where(column.to_s => { "$elemMatch" => match })
        end
      end
    end
  end
end
