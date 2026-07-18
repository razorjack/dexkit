# frozen_string_literal: true

module Dex
  # Raised when the authorization evaluator denies an operation. Denial is not
  # a business error: it propagates from both call and call!, can never be
  # converted by rescue_from, and never becomes a pattern-matchable Err
  # (Kiosk scrubs it into Err(:not_authorized) at its own boundary).
  #
  # Carries only safe reconstruction data: the operation class name, the
  # action, the reduced actor identity ({type, id} — never the full
  # descriptor), and a target descriptor (class name plus an optional
  # serializable id — targets are never assumed to have an id).
  class NotAuthorized < StandardError
    attr_reader :operation, :action, :actor_descriptor, :target_descriptor

    def initialize(operation:, action: nil, actor_descriptor: nil, target_descriptor: nil, message: nil)
      @operation = operation
      @action = action
      @actor_descriptor = actor_descriptor
      @target_descriptor = target_descriptor
      super(message || build_message)
    end

    private

    def build_message
      parts = ["#{operation} denied"]
      parts << "action :#{action}" if action
      if actor_descriptor
        actor = [actor_descriptor[:type], actor_descriptor[:id]].compact.join(":")
        parts << "actor #{actor}" unless actor.empty?
      end
      if target_descriptor
        target = [target_descriptor[:class], target_descriptor[:id]].compact.join(":")
        parts << "target #{target}" unless target.empty?
      end

      first, *rest = parts
      rest.empty? ? first : "#{first} (#{rest.join(", ")})"
    end
  end
end
