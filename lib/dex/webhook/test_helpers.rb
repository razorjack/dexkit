# frozen_string_literal: true

module Dex
  class Webhook
    # Test helpers for webhook classes.
    #
    #   class ChargeSucceededTest < Minitest::Test
    #     include Dex::Webhook::TestHelpers
    #     testing Stripe::ChargeSucceeded
    #
    #     def test_marks_order_paid
    #       receipt = deliver_verified(payload: { "id" => "evt_1", ... })
    #       assert_handled receipt
    #     end
    #   end
    #
    # deliver_webhook runs the real flow, verification included — the
    # honest tool for verifier tests against raw fixtures. The bypass is
    # explicit in the name: deliver_verified delivers as-if-already-
    # verified, the everyday unit-test tool for extraction and perform.
    module TestHelpers
      extend Dex::Concern

      # Parsed raw fixture: exact body bytes plus the header block. Built
      # by fixture_request, consumed by deliver_webhook/deliver_verified.
      FixtureRequest = Data.define(:body, :headers, :method, :url, :content_type)

      module ClassMethods
        def testing(webhook_class)
          unless webhook_class.is_a?(Class) && webhook_class < Dex::Webhook
            raise ArgumentError,
              "testing expects a Dex::Webhook subclass, got #{webhook_class.inspect}."
          end

          @_dex_webhook_subject = webhook_class
        end

        def _dex_webhook_subject
          return @_dex_webhook_subject if defined?(@_dex_webhook_subject) && @_dex_webhook_subject

          superclass.respond_to?(:_dex_webhook_subject) ? superclass._dex_webhook_subject : nil
        end
      end

      # Runs the real flow, verification included.
      def deliver_webhook(request = nil, to: nil, **options)
        owner = _dex_webhook_owner(to)
        request = request ? _dex_webhook_coerce_request(owner, request) : _dex_webhook_request(owner, **options)
        owner.receive(request)
      end

      # Delivers as-if-already-verified: every other fixed phase (parse,
      # route, extract, dedup, execute) still runs.
      def deliver_verified(request = nil, to: nil, **options)
        owner = _dex_webhook_owner(to)
        request = request ? _dex_webhook_coerce_request(owner, request) : _dex_webhook_request(owner, **options)
        Dex::Webhook::Receiver.receive(owner, request, skip_verification: true)
      end

      # Reads a raw-bytes fixture from test/fixtures/webhooks/ and builds
      # a request from it. Fixtures are HTTP-message shaped — an optional
      # request line, header lines, a blank line, then the exact body
      # bytes — or plain body bytes with no header block:
      #
      #   POST /webhooks/stripe HTTP/1.1
      #   Stripe-Signature: t=1492774577,v1=5257a86...
      #
      #   {"id":"evt_1",...}
      def fixture_request(relative_path)
        path = File.join(webhook_fixture_path, relative_path)
        unless File.exist?(path)
          raise ArgumentError,
            "Webhook fixture not found: #{path}. Copy a raw delivery from the provider " \
            "dashboard into #{webhook_fixture_path}."
        end

        _dex_webhook_parse_fixture(File.binread(path))
      end

      # Override in your test class to relocate fixtures.
      def webhook_fixture_path
        root = (defined?(Rails) && Rails.respond_to?(:root) && Rails.root) ? Rails.root.to_s : Dir.pwd
        File.join(root, "test", "fixtures", "webhooks")
      end

      private

      def _dex_webhook_owner(explicit)
        subject = explicit || self.class._dex_webhook_subject
        unless subject
          raise ArgumentError,
            "No webhook class to deliver to. Declare `testing MyWebhook` in the test class " \
            "or pass to: explicitly."
        end

        owner = subject._webhook_endpoint_class
        unless owner
          raise ArgumentError,
            "#{subject.name || subject} has no endpoint — it is not routed under a " \
            "dispatcher and owns no verify of its own."
        end

        owner
      end

      def _dex_webhook_request(owner, payload: nil, body: nil, headers: {}, method: "POST",
        url: nil, content_type: nil)
        if payload && body
          raise ArgumentError, "deliver takes payload: (a Hash) or body: (raw bytes), not both."
        end

        if payload
          body = JSON.generate(payload)
          content_type ||= "application/json"
        end

        Dex::Webhook::Request.new(
          raw_body: body || "",
          headers: headers,
          method: method,
          url: url,
          content_type: content_type || "application/json",
          owner: owner
        )
      end

      def _dex_webhook_parse_fixture(bytes)
        head, _separator, tail = bytes.partition(/\r?\n\r?\n/)
        lines = head.split(/\r?\n/)

        request_line = lines.first&.match(/\A([A-Z]+) (\S+)(?: HTTP\/[\d.]+)?\z/)
        header_lines = request_line ? lines[1..] : lines
        # RFC 7230 token characters only for header names, so a JSON line
        # like {"id": "x"} never parses as a header — the whole file then
        # falls through to "everything is the body".
        header_pairs = header_lines.map do |line|
          line.match(%r{\A([A-Za-z0-9!#$%&'*+.^_`|~-]+):[ \t]*(.*)\z})
        end

        # No blank-line separator or unparsable head: the whole file is
        # the body.
        if tail.empty? || (!request_line && header_pairs.any?(&:nil?))
          return FixtureRequest.new(body: bytes, headers: {}, method: "POST", url: nil,
            content_type: nil)
        end

        headers = header_pairs.compact.to_h { |match| [match[1], match[2]] }
        host = headers.find { |name, _| name.casecmp("host").zero? }&.last
        path = request_line && request_line[2]

        FixtureRequest.new(
          body: tail,
          headers: headers,
          method: request_line ? request_line[1] : "POST",
          url: ("https://#{host}#{path}" if host && path),
          content_type: headers.find { |name, _| name.casecmp("content-type").zero? }&.last
        )
      end

      def _dex_webhook_coerce_request(owner, request)
        return request unless request.is_a?(FixtureRequest)

        Dex::Webhook::Request.new(
          raw_body: request.body,
          headers: request.headers,
          method: request.method,
          url: request.url,
          content_type: request.content_type,
          owner: owner
        )
      end
    end
  end
end

require_relative "test_helpers/assertions"
