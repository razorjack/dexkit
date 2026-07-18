# frozen_string_literal: true

module Dex
  module Authorize
    # Bridge adapter for Action Policy. Honors with: (explicit policy),
    # namespace: (lookup namespace), and native named/typed relation
    # scopes via scope_type:/scope_name:.
    #
    # The principal enters the policy as the :user authorization context —
    # that key is reserved, so config.authorization_context must not set
    # it (the evaluator's context snapshot enforces the collision).
    class ActionPolicy
      CAPABILITIES = %i[policy namespace scope_type scope_name].freeze

      def initialize
        require "action_policy"
      rescue LoadError
        raise ArgumentError,
          "Dex::Authorize::ActionPolicy requires the action_policy gem. " \
          "Add `gem \"action_policy\"` to your Gemfile."
      end

      def capabilities
        CAPABILITIES
      end

      def reserved_context_key
        :user
      end

      def allowed?(check)
        record = check.target || check.subject
        policy = build_policy(record, check.policy, check.namespace, check.principal, check.policy_context)
        policy.apply(:"#{check.action}?")
      end

      def scope(request)
        policy = build_policy(request.subject, request.policy, request.namespace,
          request.principal, request.policy_context)

        policy.apply_scope(
          request.subject.all,
          type: request.scope_type || :active_record_relation,
          name: request.scope_name || :default
        )
      end

      private

      def build_policy(record, explicit_policy, namespace, principal, policy_context)
        policy_class = explicit_policy ||
          ::ActionPolicy.lookup(record, namespace: namespace, allow_nil: false)

        context = { user: principal }
        policy_context&.each { |key, value| context[key.to_sym] = value }
        policy_class.new(record, **context)
      end
    end
  end
end
