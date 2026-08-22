# frozen_string_literal: true

module Dex
  class Webhook
    module TestHelpers
      # Receipt assertions. Each failure message carries the receipt's
      # actual status and — for :failed — the captured exception, so a
      # surprising outcome explains itself.
      def assert_handled(receipt)
        _dex_assert_receipt_status(receipt, :handled)
      end

      def assert_accepted(receipt)
        _dex_assert_receipt_status(receipt, :accepted)
      end

      def assert_discarded(receipt, code = nil)
        _dex_assert_receipt_status(receipt, :discarded)
        if code
          assert_equal code, receipt.code,
            "Expected the delivery to be discarded with #{code.inspect}, got #{receipt.code.inspect}"
        end
      end

      def assert_unmatched(receipt)
        _dex_assert_receipt_status(receipt, :unmatched)
      end

      def assert_duplicate(receipt)
        _dex_assert_receipt_status(receipt, :duplicate)
      end

      def assert_rejected(receipt)
        _dex_assert_receipt_status(receipt, :rejected)
      end

      def assert_malformed(receipt)
        _dex_assert_receipt_status(receipt, :malformed)
      end

      def assert_failed(receipt, code = nil)
        _dex_assert_receipt_status(receipt, :failed)
        if code
          assert_equal code, receipt.code,
            "Expected the delivery to fail with #{code.inspect}, got #{receipt.code.inspect}"
        end
      end

      def assert_unauthorized(receipt)
        _dex_assert_receipt_status(receipt, :unauthorized)
      end

      def assert_oversized(receipt)
        _dex_assert_receipt_status(receipt, :oversized)
      end

      def assert_concurrent(receipt)
        _dex_assert_receipt_status(receipt, :concurrent)
      end

      private

      def _dex_assert_receipt_status(receipt, expected)
        unless receipt.is_a?(Dex::Webhook::Receipt)
          flunk "Expected a Dex::Webhook::Receipt, got #{receipt.inspect}"
        end

        message = "Expected receipt status #{expected.inspect}, got #{receipt.status.inspect}"
        message << " (code: #{receipt.code.inspect})" if receipt.code
        if receipt.exception
          message << "\nCaptured exception: #{receipt.exception.class}: #{receipt.exception.message}"
        end
        assert_equal expected, receipt.status, message
      end
    end
  end
end
