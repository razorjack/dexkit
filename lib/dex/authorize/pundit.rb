# frozen_string_literal: true

module Dex
  module Authorize
    # Bridge adapter for Pundit. Honors with: (explicit policy class);
    # everything else — namespace:, scope_type:, scope_name: — is rejected
    # by capability validation: Pundit has no namespace or typed/named
    # scope concepts, and a silently ignored option would be a lie.
    #
    # Scopes use the conventional Policy::Scope.new(user, base).resolve.
    # Pundit scopes are deliberately loose (any iterable); the evaluator's
    # scope-result validation enforces queryable + same-model afterwards.
    class Pundit
      CAPABILITIES = %i[policy].freeze

      def initialize
        require "pundit"
      rescue LoadError
        raise ArgumentError,
          "Dex::Authorize::Pundit requires the pundit gem. Add `gem \"pundit\"` to your Gemfile."
      end

      def capabilities
        CAPABILITIES
      end

      def allowed?(check)
        record = check.target || check.subject
        policy_class = check.policy || ::Pundit::PolicyFinder.new(record).policy!
        policy = policy_class.new(check.principal, record)
        policy.public_send(:"#{check.action}?")
      end

      def scope(request)
        scope_class = if request.policy
          request.policy.const_get(:Scope)
        else
          ::Pundit::PolicyFinder.new(request.subject).scope!
        end

        scope_class.new(request.principal, request.subject.all).resolve
      end
    end
  end
end
