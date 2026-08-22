# frozen_string_literal: true

module Dex
  class Webhook
    # The tagged disposition channel. discard!/fail!/reply! throw a
    # Webhook::Halt — a Dex::Halt subclass, so the shared Transaction and
    # Callback layers treat it like any other halt (fail! dispositions
    # roll back, reply commits) — while the Disposition layer can tell it
    # apart from anything else by class and by the webhook instance it
    # carries. An escaped Dex::Error from nested code is an exception,
    # never a Halt, so the two channels cannot blur.
    class Halt < Dex::Halt
      KINDS = %i[discard fail reply].freeze

      attr_reader :kind, :code, :webhook, :original, :reply

      def initialize(kind:, type:, webhook:, code: nil, message: nil, original: nil, reply: nil)
        super(type: type, error_code: code, error_message: message)
        @kind = kind
        @code = code
        @webhook = webhook
        @original = original
        @reply = reply
      end

      def self.discard(code:, message:, webhook:)
        new(kind: :discard, type: :error, code: code, message: message, webhook: webhook)
      end

      def self.fail(code:, message:, webhook:, original: nil)
        new(kind: :fail, type: :error, code: code, message: message, webhook: webhook,
          original: original)
      end

      def self.reply(reply:, webhook:)
        new(kind: :reply, type: :success, webhook: webhook, reply: reply)
      end

      def message = error_message
    end
  end
end
