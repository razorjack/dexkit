# frozen_string_literal: true

module Dex
  class Lifecycle
    module UpdateAll
      def self.build(lifecycle_class, transition_name, meta: nil, to: nil)
        backend = lifecycle_class.instance_variable_get(:@_dex_lifecycle_backend)
        unless backend
          raise ArgumentError,
            "#{lifecycle_class.name || "Lifecycle"} has no backend bound. " \
              "The mixin must be installed on the model before calling update_attrs_for."
        end

        transition = lifecycle_class.find_transition(transition_name)

        to_state =
          if transition
            transition.to.to_s
          elsif to
            unless lifecycle_class.states.include?(to)
              raise ArgumentError,
                "update_attrs_for to: #{to.inspect} is not a declared state of " \
                  "#{lifecycle_class.name || "Lifecycle"}."
            end
            to.to_s
          else
            raise ArgumentError,
              "#{lifecycle_class.name || "Lifecycle"} has no transition :#{transition_name}. " \
                "Pass to: explicitly for ad-hoc moves."
          end

        via = (transition ? transition.name : transition_name).to_s

        entry = {
          "state" => to_state,
          "via" => via,
          "at" => Time.now.utc.iso8601(6)
        }

        if meta && !meta.empty?
          entry["meta"] = meta.each_with_object({}) { |(k, v), h| h[k.to_s] = v }
        end

        if Dex::Trace.active?
          trace = Dex::Trace.current.map(&:to_h)
          entry["trace"] = trace unless trace.empty?
        end

        backend.update_all_attrs(
          lifecycle_class.state_column,
          to_state,
          lifecycle_class.history_column,
          entry
        )
      end
    end
  end
end
