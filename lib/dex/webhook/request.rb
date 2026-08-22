# frozen_string_literal: true

require "json"
require "uri"

module Dex
  class Webhook
    # The receiver's request abstraction — a small, precise surface over
    # the Rack env, not the env itself. This is also the evaluation
    # context for verify/route/dedup/actor/external_url blocks: they are
    # instance_exec'd here, so their available surface is exactly
    # raw_body, headers, url, method, content_type, query, payload, and
    # secure_compare.
    class Request
      # Raised internally when the body exceeds webhook_max_body_size.
      # Classified as :oversized (413) by the receiver.
      class Oversized < StandardError; end

      # Case-insensitive header access, no Rack env exposure.
      class Headers
        def initialize(map)
          @map = map.freeze
        end

        def [](name)
          @map[normalize(name)]
        end

        def key?(name)
          @map.key?(normalize(name))
        end

        def to_h
          @map.dup
        end

        private

        def normalize(name)
          name.to_s.downcase.tr("_", "-")
        end
      end

      # Accepts a Rack env Hash or anything exposing one via #env
      # (ActionDispatch::Request, Rack::Request). Returns the input
      # unchanged when it is already a Webhook::Request (test helpers
      # build these directly).
      def self.from(input, owner:)
        if input.is_a?(Request)
          current = input.instance_variable_get(:@owner)
          # Same owner: nothing to change. Otherwise never mutate the
          # original — return a dup carrying the new owner. A different
          # (non-nil) owner may parse differently, so drop the memoized
          # payload; a first-time owner keeps whatever was parsed under the
          # default parser.
          return input if current.equal?(owner)

          copy = input.dup
          copy.instance_variable_set(:@owner, owner)
          if current && copy.instance_variable_defined?(:@payload)
            copy.remove_instance_variable(:@payload)
          end
          return copy
        end

        env = if input.is_a?(Hash)
          input
        elsif input.respond_to?(:env)
          input.env
        else
          raise ArgumentError,
            "#{owner}.receive expects a Rack env Hash or an object responding to #env " \
            "(ActionDispatch::Request, Rack::Request), got #{input.class}."
        end

        new(env: env, owner: owner)
      end

      def initialize(env: nil, owner: nil, raw_body: nil, headers: nil, url: nil,
        method: nil, content_type: nil)
        @owner = owner
        if env
          @env = env
          @raw_body = read_body(env)
          @headers = Headers.new(header_map(env))
          @method = env["REQUEST_METHOD"]&.upcase || "POST"
          @content_type = env["CONTENT_TYPE"]
          @url = url
        else
          @env = nil
          @raw_body = (raw_body || "").dup.force_encoding(Encoding::BINARY).freeze
          @headers = headers.is_a?(Headers) ? headers : Headers.new(normalize_header_hash(headers || {}))
          @method = method || "POST"
          @content_type = content_type
          @url = url || "https://example.test/webhooks"
        end
      end

      attr_reader :raw_body, :headers, :content_type

      # The externally visible URL — what providers like Twilio sign.
      # Proxy-aware by default; the provider base's external_url block
      # replaces the whole computation.
      def url
        @url ||= begin
          override = @owner&._webhook_external_url
          override ? instance_exec(&override).to_s : default_external_url
        end
      end

      attr_reader :method

      # Query params as a String-keyed Hash, parsed with the stdlib only
      # (no Rack). Env-built requests read QUERY_STRING; directly-built
      # requests read the query component of the URL. Enables query-based
      # verification challenges without hand-parsing the URL.
      def query
        return @query if defined?(@query)

        raw = if @env
          @env["QUERY_STRING"].to_s
        else
          url.to_s.split("?", 2)[1].to_s
        end
        @query = begin
          URI.decode_www_form(raw).to_h.freeze
        rescue ArgumentError
          {}.freeze
        end
      end

      # Lazily parsed body, deep-frozen. Parse failures raise
      # Dex::InvalidInput — classified :malformed wherever they surface,
      # including from inside a verify block.
      def payload
        return @payload if defined?(@payload)

        @payload = deep_freeze(parse_body)
      end

      def secure_compare(a, b)
        return false unless a.is_a?(String) && b.is_a?(String)

        require "active_support/security_utils"
        ActiveSupport::SecurityUtils.secure_compare(a, b)
      end

      private

      def read_body(env)
        input = env["rack.input"]
        return "".b.freeze unless input

        limit = Dex.configuration.webhook_max_body_size
        bytes = input.read(limit + 1) || "".b
        raise Oversized if bytes.bytesize > limit

        begin
          input.rewind if input.respond_to?(:rewind)
        rescue
          nil
        end
        bytes.force_encoding(Encoding::BINARY).freeze
      end

      def header_map(env)
        map = {}
        env.each do |key, value|
          next unless key.is_a?(String)

          if key.start_with?("HTTP_")
            map[key[5..].downcase.tr("_", "-")] = value
          elsif key == "CONTENT_TYPE" || key == "CONTENT_LENGTH"
            map[key.downcase.tr("_", "-")] = value
          end
        end
        map
      end

      def normalize_header_hash(hash)
        hash.each_with_object({}) do |(key, value), map|
          map[key.to_s.downcase.tr("_", "-")] = value
        end
      end

      def default_external_url
        env = @env || {}
        scheme = first_forwarded(env["HTTP_X_FORWARDED_PROTO"]) || env["rack.url_scheme"] || "https"
        host = last_forwarded(env["HTTP_X_FORWARDED_HOST"]) || env["HTTP_HOST"] ||
          [env["SERVER_NAME"], env["SERVER_PORT"]].compact.reject(&:empty?).join(":")
        path = "#{env["SCRIPT_NAME"]}#{env["PATH_INFO"]}"
        query = env["QUERY_STRING"]
        url = "#{scheme}://#{host}#{path}"
        url << "?#{query}" if query && !query.empty?
        url.freeze
      end

      def first_forwarded(value)
        value&.split(",")&.first&.strip
      end

      def last_forwarded(value)
        value&.split(",")&.last&.strip
      end

      def parse_body
        parser = @owner ? @owner._webhook_parser : { kind: :json }
        case parser[:kind]
        when :json then parse_json
        when :form then parse_form
        when :custom then parse_custom(parser[:block])
        end
      end

      def parse_json
        parsed = begin
          JSON.parse(raw_body)
        rescue JSON::ParserError, EncodingError => e
          raise Dex::InvalidInput.new(
            "#{owner_label} could not parse the request body as JSON (#{e.class}).",
            path: "$"
          )
        end
        unless parsed.is_a?(Hash)
          raise Dex::InvalidInput.new(
            "#{owner_label} parsed the request body as JSON #{parsed.class}, but the document " \
            "root must be an object. Declare `parses { |raw| ... }` returning a wrapping Hash.",
            path: "$"
          )
        end
        parsed
      end

      def parse_form
        begin
          require "rack/utils"
        rescue LoadError
          raise LoadError,
            "#{owner_label} declares `parses :form`, which uses Rack's nested-param parsing. " \
            "Add the rack gem to your Gemfile."
        end

        begin
          Rack::Utils.parse_nested_query(raw_body)
        rescue => e
          raise Dex::InvalidInput.new(
            "#{owner_label} could not parse the request body as form data (#{e.class}).",
            path: "$"
          )
        end
      end

      def parse_custom(block)
        parsed = begin
          instance_exec(raw_body, &block)
        rescue Dex::InvalidInput
          raise
        rescue => e
          raise Dex::InvalidInput.new(
            "#{owner_label} custom parser raised #{e.class}: body is unparseable.",
            path: "$"
          )
        end
        unless parsed.is_a?(Hash)
          raise ArgumentError,
            "#{owner_label} custom parser returned #{parsed.class}, but parsers must return a " \
            "Hash — prop extraction addresses into a document root. Wrap other roots in a Hash."
        end
        parsed
      end

      def owner_label
        (@owner && (@owner.name || @owner.to_s)) || "Dex::Webhook"
      end

      def deep_freeze(value)
        case value
        when Hash
          value.each_value { |nested| deep_freeze(nested) }
        when Array
          value.each { |nested| deep_freeze(nested) }
        end
        value.freeze
      end
    end
  end
end
