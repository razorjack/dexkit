# frozen_string_literal: true

module Dex
  class Lifecycle
    module Export
      module_function

      def build_hash(klass)
        klass.finalize!
        h = {}
        h[:name] = klass.name if klass.name
        desc = klass.description
        h[:description] = desc if desc
        h[:model] = klass.model_class&.name
        h[:state_column] = klass.state_column.to_s
        h[:history_column] = klass.history_column&.to_s
        h[:states] = klass.states.map(&:to_s)
        h[:initial_state] = klass.initial_state&.to_s
        h[:transitions] = klass.transitions_defs.map do |t|
          guards = klass.guards_for(t.name).map { |g| g.code.to_s }
          {
            name: t.name.to_s,
            from: t.from.map(&:to_s),
            to: t.to.to_s,
            guards: guards
          }
        end
        h
      end

      def build_json_schema(klass)
        klass.finalize!
        states_schema = klass.states.map(&:to_s)
        transitions_schema = klass.transitions_defs.map do |t|
          {
            name: t.name.to_s,
            from: t.from.map(&:to_s),
            to: t.to.to_s
          }
        end

        result = {
          "$schema": "https://json-schema.org/draft/2020-12/schema",
          type: "object"
        }
        result[:title] = klass.name if klass.name
        desc = klass.description
        result[:description] = desc if desc
        result[:properties] = {
          state: { type: "string", enum: states_schema },
          transitions: {
            type: "array",
            items: {
              type: "object",
              properties: {
                name: { type: "string" },
                from: { type: "array", items: { type: "string" } },
                to: { type: "string" }
              },
              required: %w[name from to]
            }
          }
        }
        result[:additionalProperties] = false
        result[:lifecycle] = {
          model: klass.model_class&.name,
          initial_state: klass.initial_state&.to_s,
          transitions: transitions_schema
        }
        result
      end
    end
  end
end
