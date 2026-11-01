# frozen_string_literal: true

module Dex
  class Webhook
    # The class-level declaration DSL, extended onto Dex::Webhook: the
    # envelope mechanics (source/verify/parses/route/on/abstract/dedup/
    # actor), dispositions (discard/failure), response & metadata
    # (persist_headers/unmatched/respond/external_url), execution
    # (mode/queue/retries), typed props, and their declaration-time
    # validation.
    module DSL
      # === Envelope DSL =================================================

      def source(name)
        unless name.is_a?(Symbol) && !name.to_s.strip.empty?
          raise ArgumentError,
            "source must be a Symbol naming the provider (e.g. `source :stripe`), " \
            "got #{name.inspect}."
        end
        _webhook_reject_envelope_under_dispatcher!(:source)

        @_webhook_source = name
      end

      def verify(callable = :__unset, &block)
        if block && callable != :__unset
          raise ArgumentError, "verify takes a block or a callable, not both."
        end
        if (dispatcher = _webhook_dispatcher_ancestor)
          # Verification runs on the dispatcher's endpoint before routing
          # decides a target — a verifier declared below it could never
          # run, and a declaration the runtime silently ignores would be
          # a security lie.
          raise ArgumentError,
            "#{Dex.label(self)} declares `verify` under the #{dispatcher.name} dispatcher. " \
            "Verification runs on #{dispatcher.name}'s endpoint before routing, so a " \
            "verifier here can never run — declare it on #{dispatcher.name}."
        end

        @_webhook_verify =
          if block
            { kind: :block, block: block }
          elsif callable == false
            { kind: :disabled }
          elsif callable != :__unset && callable.respond_to?(:call)
            { kind: :callable, callable: callable }
          else
            raise ArgumentError,
              "verify takes a block, an object responding to call(request), or `verify false` " \
              "to opt out explicitly, got #{callable.inspect}."
          end
      end

      def parses(format = nil, &block)
        if block && format
          raise ArgumentError, "parses takes a format Symbol or a block, not both."
        end
        _webhook_reject_envelope_under_dispatcher!(:parses)

        @_webhook_parser =
          if block
            { kind: :custom, block: block }
          elsif %i[json form].include?(format)
            { kind: format }
          else
            raise ArgumentError,
              "parses expects :json, :form, or a block taking the raw body, " \
              "got #{format.inspect}."
          end
      end

      def route(&block)
        raise ArgumentError, "route requires a block reading the discriminator." unless block

        if _webhook_own_on_values.any?
          raise ArgumentError,
            "#{Dex.label(self)} declares both `on` and `route`. A class either dispatches " \
            "deliveries (route) or handles one event (on) — never both."
        end
        if @_webhook_abstract
          raise ArgumentError,
            "#{Dex.label(self)} declares both `abstract` and `route`. A dispatcher owns an " \
            "endpoint; abstract marks a shared base that owns nothing."
        end
        if (nested = _webhook_dispatcher_ancestor)
          raise ArgumentError,
            "#{Dex.label(self)} declares `route` under the #{nested.name} dispatcher. " \
            "Nested dispatchers are not supported — each dispatcher inherits from " \
            "Dex::Webhook (or an abstract base) directly."
        end
        shadowed = _registered_webhook_classes
          .select { |k| k < self }
          .map { |k| [k, k.send(:_webhook_local_envelope_dsls)] }
          .reject { |(_klass, dsls)| dsls.empty? }
        if shadowed.any?
          detail = shadowed
            .map { |(klass, dsls)| "#{klass.name} (#{dsls.map { |d| "`#{d}`" }.join(", ")})" }
            .sort.join(", ")
          raise ArgumentError,
            "#{Dex.label(self)} declares `route`, but #{detail} beneath it declare(s) envelope " \
            "DSL that resolves on the dispatcher's endpoint before routing, so it could never " \
            "run — move it to #{Dex.label(self)}."
        end

        @_webhook_route = block
        Routing.reset!
      end

      def on(*values)
        raise ArgumentError, "on requires at least one discriminator value." if values.empty?

        invalid = values.reject { |v| v.is_a?(String) && !v.strip.empty? }
        if invalid.any?
          raise ArgumentError,
            "on values must be non-blank Strings matching the provider's discriminator, " \
            "got: #{invalid.map(&:inspect).join(", ")}."
        end
        if defined?(@_webhook_route) && @_webhook_route
          raise ArgumentError,
            "#{Dex.label(self)} declares both `route` and `on`. A class either dispatches " \
            "deliveries (route) or handles one event (on) — never both."
        end
        if @_webhook_abstract
          raise ArgumentError,
            "#{Dex.label(self)} declares both `abstract` and `on`. Remove one — abstract " \
            "marks a shared base that never answers for events itself."
        end

        @_webhook_on ||= []
        values.each { |v| @_webhook_on << v unless @_webhook_on.include?(v) }
        Routing.reset!
      end

      def abstract
        if _webhook_own_on_values.any? || (defined?(@_webhook_route) && @_webhook_route)
          raise ArgumentError,
            "#{Dex.label(self)} declares `abstract` alongside `on`/`route`. Abstract marks a " \
            "shared base that neither dispatches nor handles — remove the other declaration."
        end

        @_webhook_abstract = true
      end

      def dedup(value = :__unset, &block)
        if block && value != :__unset
          raise ArgumentError, "dedup takes a block or `dedup false`, not both."
        end
        _webhook_reject_envelope_under_dispatcher!(:dedup)

        @_webhook_dedup =
          if block
            { kind: :block, block: block }
          elsif value == false
            { kind: :disabled }
          else
            raise ArgumentError,
              "dedup takes a block returning the provider's delivery id, or `dedup false` to " \
              "opt out of delivery deduplication explicitly, got #{value.inspect}."
          end
      end

      def actor(&block)
        raise ArgumentError, "actor requires a block returning a principal or actor hash." unless block

        @_webhook_actor = block
        _webhook_validate_restorable_actor!
        block
      end

      # === Disposition DSL ==============================================

      def discard(*codes)
        _webhook_register_disposition(:discard, codes)
      end

      def failure(*codes)
        _webhook_register_disposition(:failure, codes)
      end

      # === Response & metadata DSL ======================================

      def persist_headers(*names)
        raise ArgumentError, "persist_headers requires at least one header name." if names.empty?

        invalid = names.reject { |n| n.is_a?(String) && !n.strip.empty? }
        if invalid.any?
          raise ArgumentError,
            "persist_headers expects non-blank String header names, " \
            "got: #{invalid.map(&:inspect).join(", ")}."
        end

        @_webhook_persist_headers ||= []
        names.each { |n| @_webhook_persist_headers << n unless @_webhook_persist_headers.include?(n) }
      end

      def unmatched(policy)
        unless %i[ignore error].include?(policy)
          raise ArgumentError,
            "unmatched expects :ignore (ack unknown events with 200, the default) or " \
            ":error (answer 422), got #{policy.inspect}."
        end
        _webhook_reject_envelope_under_dispatcher!(:unmatched)

        @_webhook_unmatched = policy
      end

      def respond(&block)
        raise ArgumentError, "respond requires a block taking (receipt, response)." unless block

        @_webhook_respond = block
      end

      def external_url(&block)
        raise ArgumentError, "external_url requires a block returning the external URL." unless block

        _webhook_reject_envelope_under_dispatcher!(:external_url)
        @_webhook_external_url = block
      end

      # === Execution DSL ================================================

      def mode(name, queue: nil)
        Event::Handler.validate_mode!(name,
          subject: "#{Dex.label(self)} mode",
          inline_alternative: "declare `mode :inline` to handle deliveries in the request")

        if name == :inline && defined?(@_webhook_retries) && @_webhook_retries
          raise ArgumentError,
            "#{Dex.label(self)} declares `mode :inline` but `retries` is already set. " \
            "`retries` applies only to async webhooks. Remove `retries` or declare `mode :async`."
        end

        @_webhook_mode = name
        self.queue(queue) if queue
        _webhook_validate_restorable_actor!
        name
      end

      def queue(name)
        valid = (name.is_a?(String) || name.is_a?(Symbol)) && !name.to_s.strip.empty?
        unless valid
          raise ArgumentError, "queue expects a non-blank String or Symbol, got #{name.inspect}."
        end

        @_webhook_queue = name.to_s
      end

      def retries(count, **opts)
        validate_options!(opts, %i[wait], :retries)
        raise ArgumentError, "retries count must be a positive Integer" unless count.is_a?(Integer) && count > 0

        if opts.key?(:wait)
          wait = opts[:wait]
          unless wait.is_a?(Numeric) || wait.is_a?(Proc)
            raise ArgumentError, "wait: must be Numeric or Proc"
          end
        end

        if defined?(@_webhook_mode) && @_webhook_mode == :inline
          raise ArgumentError,
            "#{Dex.label(self)} declares `retries` but `mode :inline` is already set. " \
            "`retries` applies only to async webhooks. Remove `retries` or declare `mode :async`."
        end

        @_webhook_retries = { count: count, **opts }
      end

      # === Props ========================================================

      def prop(name, type, kind = :keyword, at: nil, coerce: nil, **options, &block)
        if Dex::RefType.ref?(type)
          raise ArgumentError,
            "Property :#{name} uses _Ref, which is rejected on webhook props. Webhook " \
            "payloads carry the provider's identifiers — auto-fetching records from " \
            "untrusted input would let a forged payload choose a database read. Declare " \
            "the external id as a String/Integer and resolve it inside an authorized " \
            "operation (e.g. Order.find_by(stripe_charge_id:))."
        end
        if coerce && !coerce.respond_to?(:call)
          raise ArgumentError, "Property :#{name} coerce: must respond to #call, got #{coerce.inspect}."
        end

        path = Extraction.normalize_path(name, at)
        super(name, type, kind, **options, &block)
        _webhook_prop_paths_own[name] = path
        _webhook_prop_coercions_own[name] = coerce
        name
      end

      private

      # The envelope-owner DSLs this class declares locally — used to
      # reject them on classes sitting under a dispatcher, both when they
      # are declared and when a `route` later shadows them.
      def _webhook_local_envelope_dsls
        ENVELOPE_OWNER_DSLS.filter_map do |dsl, ivar|
          dsl unless instance_variable_get(ivar).nil?
        end
      end

      def _webhook_reject_envelope_under_dispatcher!(dsl)
        dispatcher = _webhook_dispatcher_ancestor
        return unless dispatcher

        raise ArgumentError,
          "#{Dex.label(self)} declares `#{dsl}` under the #{dispatcher.name} dispatcher. " \
          "`#{dsl}` resolves on #{dispatcher.name}'s endpoint before routing, so this " \
          "declaration can never take effect — declare it on #{dispatcher.name}."
      end

      def _webhook_register_disposition(kind, codes)
        message = codes.pop if codes.last.is_a?(String)

        raise ArgumentError, "#{kind} requires at least one code." if codes.empty?

        invalid = codes.reject { |c| c.is_a?(Symbol) }
        if invalid.any?
          raise ArgumentError, "#{kind} codes must be Symbols, got: #{invalid.map(&:inspect).join(", ")}"
        end

        if message && codes.size != 1
          raise ArgumentError,
            "#{kind} with a message takes exactly one code, got: #{codes.map(&:inspect).join(", ")}. " \
            "Declare messages one code at a time."
        end

        own = instance_variable_get(:"@_webhook_#{kind}s") ||
          instance_variable_set(:"@_webhook_#{kind}s", [])
        codes.each { |code| own << { code: code, message: message } }
      end

      def _webhook_prop_paths_own
        @_webhook_prop_paths ||= {}
      end

      def _webhook_prop_coercions_own
        @_webhook_prop_coercions ||= {}
      end
    end
  end
end
