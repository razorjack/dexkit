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
        h[:transitions] = transition_list(klass)
        h
      end

      # Schema for the lifecycle-managed fields of a record: the state column
      # (an enum of declared states) and, when history is configured, the
      # history column (an array of entry objects). The machine definition --
      # transitions with their guards -- rides along under the custom
      # `lifecycle` keyword, which JSON Schema 2020-12 permits and validators
      # ignore.
      def build_json_schema(klass)
        klass.finalize!

        states = klass.states.map(&:to_s)
        properties = {
          klass.state_column.to_s => {
            type: "string",
            enum: states,
            description: "Current lifecycle state. Initial: #{klass.initial_state}."
          }
        }

        if klass.history_column
          properties[klass.history_column.to_s] = {
            type: "array",
            description: "Transition history, oldest first.",
            items: {
              type: "object",
              properties: {
                state: { type: "string", enum: states },
                via: { type: "string", enum: klass.transition_names.map(&:to_s) },
                at: { type: "string", format: "date-time" },
                meta: { type: "object" },
                trace: { type: "array", items: { type: "object" } }
              },
              required: %w[state at]
            }
          }
        end

        result = {
          "$schema": "https://json-schema.org/draft/2020-12/schema",
          type: "object"
        }
        result[:title] = klass.name if klass.name
        desc = klass.description
        result[:description] = desc if desc
        result[:properties] = properties
        result[:required] = [klass.state_column.to_s]
        result[:lifecycle] = {
          model: klass.model_class&.name,
          initial_state: klass.initial_state&.to_s,
          transitions: transition_list(klass)
        }
        result
      end

      def transition_list(klass)
        klass.transitions_defs.map do |t|
          {
            name: t.name.to_s,
            from: t.from.map(&:to_s),
            to: t.to.to_s,
            guards: klass.guards_for(t.name).map { |g| g.code.to_s }
          }
        end
      end
    end
  end
end
