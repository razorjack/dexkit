# frozen_string_literal: true

module Dex
  class Webhook
    # Role resolution, ancestry-based configuration readers, endpoint and
    # async validation, introspection/export, and the receiving surface
    # (receive/receive!/endpoint, recover/prune), extended onto
    # Dex::Webhook. Reads what DSL declares.
    module Roles
      # === Introspection & export =======================================

      def contract
        Contract.new(source_class: self)
      end

      def to_h
        contract.to_h
      end

      def export(format: :hash, **options)
        unless %i[hash json_schema].include?(format)
          raise ArgumentError, "unknown format: #{format.inspect}. Known: :hash, :json_schema"
        end

        registry.sort_by(&:name).map do |klass|
          (format == :hash) ? klass.to_h : klass.contract.to_json_schema(**options)
        end
      end

      # === Receiving ====================================================

      # Never raises: every outcome — including captured exceptions —
      # becomes a Receipt. (Endpoint misdeclaration still raises: that is
      # a boot error, not a delivery outcome.)
      def receive(request)
        Receiver.receive(self, request)
      end

      # Propagates exceptions after recording them, for callers whose own
      # middleware owns error tracking.
      def receive!(request)
        receipt = Receiver.receive(self, request)
        raise receipt.exception if receipt.exception

        receipt
      end

      def endpoint
        Endpoint.new(self)
      end

      # Endpoint requirements, enforced at mount and on every receive.
      def _webhook_validate_endpoint!
        if !_webhook_endpoint_owner? && !(_webhook_role == :undeclared && !_webhook_dispatcher_ancestor)
          owner = _webhook_endpoint_class
          raise ArgumentError,
            "#{_webhook_label} does not own an endpoint" \
            "#{" — deliveries for it enter through #{owner.name}" if owner}. " \
            "Mount the class that declares `route` (or a single-webhook class with its " \
            "own `verify`)."
        end
        unless _webhook_source
          raise ArgumentError,
            "#{_webhook_label} owns an endpoint but declares no source. " \
            "Declare `source :provider` — it names the default actor, dedup namespace, " \
            "and instrumentation payloads."
        end
        unless _webhook_verify
          raise ArgumentError,
            "#{_webhook_label} owns an endpoint but declares no verify. Verification is " \
            "required — declare a verify block wiring your provider's signature check, or " \
            "`verify false` if the endpoint is genuinely secured elsewhere (mTLS, private " \
            "network, gateway-verified)."
        end
        unless _webhook_dedup
          raise ArgumentError,
            "#{_webhook_label} owns an endpoint but declares no dedup stance. Providers " \
            "deliver at-least-once — declare `dedup { payload[\"id\"] }` backed by the " \
            "delivery store, or `dedup false` to opt out of delivery deduplication explicitly."
        end
        if _webhook_dedup[:kind] == :block && Dex.configuration.webhook_store.nil?
          raise ArgumentError,
            "#{_webhook_label} declares `dedup` but no webhook_store is configured. " \
            "The dedup protocol needs the WebhookDelivery store — run " \
            "`bin/rails generate dex:webhook #{_webhook_source || "<provider>"}` and set " \
            "Dex.configuration.webhook_store to the generated model."
        end

        if _webhook_role == :dispatcher
          Routing.table_for(self)
        else
          Routing.validate_single!(self)
        end
        true
      end

      # Worker-side requirements for async webhooks, enforced at
      # declaration where possible and again when routing loads.
      def _webhook_validate_async_requirements!
        _webhook_validate_restorable_actor!
        return unless _webhook_mode == :async
        return if Dex.configuration.webhook_store

        raise ArgumentError,
          "#{_webhook_label} declares `mode :async` but no webhook_store is configured. " \
          "Async delivery is durability-first: the claim + snapshot row is the outbox. " \
          "Run `bin/rails generate dex:webhook #{_webhook_source || "<provider>"}` and set " \
          "Dex.configuration.webhook_store to the generated model."
      end

      # === Role & configuration introspection ===========================

      def _webhook_role
        return :root if self == Dex::Webhook
        return :dispatcher if defined?(@_webhook_route) && @_webhook_route
        return :concrete if _webhook_own_on_values.any?
        return :abstract if defined?(@_webhook_abstract) && @_webhook_abstract
        return :concrete if defined?(@_webhook_verify) && @_webhook_verify

        :undeclared
      end

      def _webhook_endpoint_owner?
        role = _webhook_role
        role == :dispatcher || (role == :concrete && _webhook_own_on_values.empty?)
      end

      # The class whose endpoint deliveries for this class enter through:
      # self for owners, the nearest dispatcher ancestor for routed leaves.
      def _webhook_endpoint_class
        return self if _webhook_endpoint_owner?

        _webhook_dispatcher_ancestor
      end

      def _webhook_source = _webhook_nearest(:@_webhook_source)
      def _webhook_verify = _webhook_nearest(:@_webhook_verify)
      def _webhook_dedup = _webhook_nearest(:@_webhook_dedup)
      def _webhook_actor = _webhook_nearest(:@_webhook_actor)
      def _webhook_respond = _webhook_nearest(:@_webhook_respond)
      def _webhook_external_url = _webhook_nearest(:@_webhook_external_url)
      def _webhook_route_block = _webhook_nearest(:@_webhook_route)

      def _webhook_parser
        _webhook_nearest(:@_webhook_parser) || { kind: :json }
      end

      def _webhook_unmatched
        _webhook_nearest(:@_webhook_unmatched) || :ignore
      end

      def _webhook_mode
        _webhook_nearest(:@_webhook_mode) || :inline
      end

      def _webhook_queue
        _webhook_nearest(:@_webhook_queue) || Dex.configuration.webhook_queue
      end

      def _webhook_retry_config
        # Retries only apply to async webhooks — don't let an inherited
        # config lie when the effective mode is :inline.
        return nil if _webhook_mode == :inline

        _webhook_nearest(:@_webhook_retries)
      end

      def _webhook_on_values
        _webhook_own_on_values.dup.freeze
      end

      def _webhook_local_verify?
        !!(defined?(@_webhook_verify) && @_webhook_verify)
      end

      def _webhook_persist_headers
        list = []
        _webhook_ancestry.reverse_each do |klass|
          own = klass.instance_variable_get(:@_webhook_persist_headers)
          own&.each { |n| list << n unless list.include?(n) }
        end
        list.freeze
      end

      def _webhook_discard_codes = _webhook_disposition_codes(:discard)

      # Codes mapped via rescue_from ... as: count as declared failure
      # codes — they reach the disposition channel and belong in the
      # contract, and fail! may use them directly.
      def _webhook_failure_codes
        codes = _webhook_disposition_codes(:failure).dup
        Layer::Rescue.handlers(self).each do |handler|
          codes << handler[:code] unless codes.include?(handler[:code])
        end
        codes.freeze
      end

      def _webhook_disposition_message(kind, code)
        _webhook_ancestry.each do |klass|
          list = klass.instance_variable_get(:"@_webhook_#{kind}s")
          entry = list&.reverse_each&.find { |e| e[:code] == code && e[:message] }
          return entry[:message] if entry
        end
        nil
      end

      def _webhook_prop_path(name)
        _webhook_ancestry.each do |klass|
          own = klass.instance_variable_get(:@_webhook_prop_paths)
          return own[name] if own&.key?(name)
        end
        [name.to_s]
      end

      def _webhook_prop_coercion(name)
        _webhook_ancestry.each do |klass|
          own = klass.instance_variable_get(:@_webhook_prop_coercions)
          return own[name] if own&.key?(name)
        end
        nil
      end

      # Custom actors on async webhooks must be restorable through the
      # identity contract. Checked at declaration (actor/mode) and again
      # when routing loads, so misconfiguration fails at boot, not on the
      # worker.
      def _webhook_validate_restorable_actor!
        return unless _webhook_mode == :async
        return unless _webhook_actor
        return if Dex.configuration.principal_loader

        raise ArgumentError,
          "#{_webhook_label} declares a custom `actor` with `mode :async`, but no " \
          "principal_loader is configured. Async custom actors are restored through " \
          "Dex.configuration.principal_loader on the worker — configure it, or drop the " \
          "custom actor to use the default webhook:<source> actor."
      end

      def reset_routing!
        Routing.reset!
      end

      # Re-drives persisted-but-abandoned deliveries: expired leases and
      # failed rows with a due retry. Idempotent — cron it, wire it to
      # your supervisor, or call it after deploys; scheduling policy is
      # yours. Returns { reenqueued:, rerun:, abandoned:, skipped: }.
      def recover(now: Time.now.utc)
        Delivery.recover(now: now)
      end

      # Prunes terminal delivery rows past their retention windows.
      # Returns { completed:, abandoned: } deletion counts.
      def prune(now: Time.now.utc)
        Delivery.prune(now: now)
      end

      private

      def _webhook_label
        name || superclass&.name || "Dex::Webhook"
      end

      def _webhook_ancestry
        chain = []
        klass = self
        while klass
          chain << klass
          break if klass == Dex::Webhook

          klass = klass.superclass
        end
        chain
      end

      def _webhook_nearest(ivar)
        _webhook_ancestry.each do |klass|
          value = klass.instance_variable_get(ivar)
          return value unless value.nil?
        end
        nil
      end

      def _webhook_own_on_values
        (defined?(@_webhook_on) && @_webhook_on) ? @_webhook_on : []
      end

      def _webhook_dispatcher_ancestor
        klass = superclass
        while klass && klass != Dex::Webhook
          return klass if klass.instance_variable_get(:@_webhook_route)

          klass = klass.superclass
        end
        nil
      end

      def _webhook_disposition_codes(kind)
        codes = []
        _webhook_ancestry.reverse_each do |klass|
          list = klass.instance_variable_get(:"@_webhook_#{kind}s")
          list&.each { |e| codes << e[:code] unless codes.include?(e[:code]) }
        end
        codes.freeze
      end
    end
  end
end
