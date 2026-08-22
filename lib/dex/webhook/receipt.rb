# frozen_string_literal: true

module Dex
  class Webhook
    # Frozen value object carrying everything the wire answer and the
    # tests need: the Dex outcome classification, the declared
    # discard!/error! code when one applies, the resolved HTTP rendering,
    # identification, and (for :failed) the captured exception.
    class Receipt < Data.define(:status, :code, :http_status, :webhook_class, :execution_id,
      :delivery_id, :response_headers, :response_body, :exception)
      STATUSES = %i[
        handled accepted duplicate concurrent unmatched discarded
        rejected malformed oversized unauthorized failed
      ].freeze

      # Dex's outcome classification with default rendering — not promises
      # about provider behavior. Rendering is provider-tunable via respond.
      DEFAULT_HTTP_STATUS = {
        handled: 200,
        duplicate: 200,
        unmatched: 200,
        discarded: 200,
        unauthorized: 200,
        accepted: 202,
        rejected: 401,
        oversized: 413,
        malformed: 422,
        concurrent: 503,
        failed: 500
      }.freeze

      STATUSES.each do |name|
        define_method(:"#{name}?") { status == name }
      end
    end
  end
end
