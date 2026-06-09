# frozen_string_literal: true

module Dex
  class Lifecycle
    module UpdateAll
      def self.build(lifecycle_class, transition_name, meta: nil, to: nil)
        backend = lifecycle_class._backend
        unless backend
          raise ArgumentError,
            "#{lifecycle_class.name || "Lifecycle"} has no backend bound. " \
              "The mixin must be installed on the model before calling update_attrs_for."
        end

        if meta && !meta.is_a?(Hash)
          raise ArgumentError, "update_attrs_for meta: must be a Hash, got #{meta.class} #{meta.inspect}"
        end

        transition = lifecycle_class.find_transition(transition_name)

        if transition && to
          raise ArgumentError,
            ":#{transition_name} is a declared transition of #{lifecycle_class.name || "Lifecycle"}; " \
              "its target is :#{transition.to}. Pass to: only for ad-hoc moves with an undeclared name."
        end

        to_state =
          if transition
            transition.to.to_s
          elsif to
            unless to.is_a?(Symbol)
              raise ArgumentError, "update_attrs_for to: must be a Symbol, got #{to.class} #{to.inspect}"
            end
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

        entry = History.entry(state: to_state, via: transition ? transition.name : transition_name, meta: meta)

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
