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

        def install_seed_hook(_model, _column, _initial_state)
        end

        def bulk_update_attrs(state_column, to_state, history_column, entry)
          attrs = { "$set" => { state_column.to_s => to_state.to_s } }
          if history_column
            attrs["$push"] = { history_column.to_s => entry }
          end
          attrs
        end

        def history_contains_fragment(scope, column, conditions)
          match = conditions.each_with_object({}) do |(key, value), h|
            if key == :meta
              value.each { |mk, mv| h["meta.#{mk}"] = mv }
            else
              h[key.to_s] = value.to_s
            end
          end

          scope.where(column.to_s => { "$elemMatch" => match })
        end

        def locking_enabled?
          false
        end

        def concurrent_save_error?(_error)
          false
        end
      end
    end
  end
end
