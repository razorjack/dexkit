# frozen_string_literal: true

module Dex
  class Webhook
    # The WebhookDelivery protocol: leased, fenced claims on a single
    # delivery store.
    #
    #   claim (atomic, unique on key; issues claim_token + lease_until)
    #     → processing (lease renewed while working / awaiting retry)
    #         → completed | discarded | failed (reclaimable) | abandoned
    #     expired lease → atomic takeover (fresh token; old token fenced)
    #
    # Every terminal transition is compare-and-swap on the caller's
    # claim_token; a fenced-out caller's result is dropped and
    # instrumented (:webhook_fenced).
    module Delivery
      # Statuses an expired or dead claim can be taken over from.
      TAKEOVER_STATUSES = %w[processing failed abandoned].freeze

      module_function

      def store!
        Dex.configuration.webhook_store || raise(ArgumentError,
          "No webhook_store is configured. Set Dex.configuration.webhook_store to your " \
          "WebhookDelivery model (bin/rails generate dex:webhook <provider> creates one).")
      end

      # Atomic insert-or-takeover. Returns one of:
      #   { status: :claimed, record:, token:, store: }
      #   { status: :duplicate, record: }
      #   { status: :concurrent, retry_after: <seconds> }
      def claim(key:, attrs:)
        store = store!
        adapter = Store.adapter_for(store)
        token = Dex::Id.generate("whc_")
        now = Time.now.utc

        record = adapter.insert(store, Store.safe_attrs(store, attrs.merge(
          key: key, status: "processing", claim_token: token,
          lease_until: now + Dex.configuration.webhook_lease, attempts: 0
        )))
        return { status: :claimed, record: record, token: token, store: store } if record

        contest_claim(store, adapter, key, attrs, token, now)
      end

      # A key collision: the row exists. Terminal rows are duplicates;
      # live leases are concurrent deliveries; expired leases are taken
      # over atomically.
      def contest_claim(store, adapter, key, attrs, token, now)
        record = adapter.find(store, key)
        # The row vanished between insert and find (pruned mid-flight) —
        # answer busy; the provider's redelivery will claim cleanly.
        return { status: :concurrent, retry_after: 1 } unless record

        status = record.status.to_s
        return { status: :duplicate, record: record } if %w[completed discarded].include?(status)

        lease_until = record.lease_until&.to_time
        if lease_until && lease_until > now
          return { status: :concurrent, retry_after: (lease_until - now).ceil.clamp(1, 3600) }
        end

        # A provider redelivery is a fresh delivery: reset the attempt
        # budget, refresh the snapshot, rotate the fencing token. The CAS
        # includes the observed lease so an owner renewing between our
        # read and this write keeps the claim.
        taken = adapter.cas_update(store, key,
          token: record.claim_token, allowed: TAKEOVER_STATUSES,
          lease: record.lease_until,
          set: Store.safe_attrs(store, attrs.merge(
            status: "processing", claim_token: token,
            lease_until: now + Dex.configuration.webhook_lease,
            attempts: 0, next_retry_at: nil, terminal_at: nil,
            code: nil, error_class: nil, error_message: nil
          )))
        if taken
          { status: :claimed, record: adapter.find(store, key), token: token, store: store }
        else
          record = adapter.find(store, key)
          if record && %w[completed discarded].include?(record.status.to_s)
            { status: :duplicate, record: record }
          else
            { status: :concurrent, retry_after: 1 }
          end
        end
      end

      # === Fenced transitions ===========================================

      # Inline finalization: map the receiver's outcome onto the claim.
      # :accepted stays processing — the worker owns finalization.
      def finalize(claim, outcome)
        now = Time.now.utc
        case outcome.status
        when :handled
          transition(claim, status: "completed", terminal_at: now, lease_until: now)
        when :discarded
          transition(claim, status: "discarded", code: outcome.code.to_s, terminal_at: now,
            lease_until: now)
        when :unauthorized
          transition(claim, status: "discarded", code: "unauthorized", terminal_at: now,
            lease_until: now)
        when :failed
          fail_claim(claim, code: outcome.code&.to_s, exception: outcome.exception,
            next_retry_at: nil, now: now)
        end
      end

      # Records a failure. With next_retry_at, the lease is renewed
      # through the retry window so redeliveries answer :concurrent;
      # without one, the lease is released so the provider's redelivery
      # reclaims immediately.
      def fail_claim(claim, code:, exception:, next_retry_at:, now: Time.now.utc)
        lease_until = next_retry_at ? next_retry_at + Dex.configuration.webhook_lease : now
        transition(claim,
          status: "failed",
          code: code,
          attempts: claim[:record].attempts.to_i + 1,
          next_retry_at: next_retry_at,
          lease_until: lease_until,
          terminal_at: next_retry_at ? nil : now,
          error_class: exception&.class&.name,
          error_message: exception && exception.message.to_s[0, 500])
      end

      # CAS transition from the live "processing" state. Returns false
      # (and instruments) when fenced out by a takeover.
      def transition(claim, allowed: %w[processing], **set)
        store = claim[:store]
        ok = Store.adapter_for(store).cas_update(store, claim[:record].key,
          token: claim[:token], allowed: allowed, set: Store.safe_attrs(store, set))
        unless ok
          Dex::Instrumentation.notify(:webhook_fenced,
            key: claim[:record].key,
            webhook_class: claim[:record].webhook_class,
            intended_status: set[:status])
        end
        ok
      end

      # Terminal worker-side failures reach error-tracker subscribers —
      # the receiver only saw :accepted, so without this a delivery that
      # dies on the worker never reaches :webhook_failed. Fires for every
      # terminal failure, whether it carries an exception or a declared
      # fail! code with no exception (subscribers must handle
      # exception: nil). Intermediate retried attempts stay on
      # :webhook_retrying.
      def notify_terminal_failure(klass, claim, outcome, attempt:)
        Dex::Instrumentation.notify(:webhook_failed,
          status: :failed,
          code: outcome.code,
          source: klass._webhook_source,
          class: klass,
          delivery_key: claim[:record].key,
          delivery_id: claim[:record].external_id,
          attempt_number: attempt,
          exception: outcome.exception)
      end

      # Renews the caller's lease; false means the claim was taken over.
      def renew(claim, now: Time.now.utc)
        transition(claim, allowed: %w[processing failed],
          status: "processing", lease_until: now + Dex.configuration.webhook_lease,
          terminal_at: nil)
      end

      # Consume-once acquisition for workers: atomically exchanges the
      # caller's token for a fresh one and renews the lease. An
      # at-least-once queue can deliver the same job twice with the same
      # token — only the copy that wins this exchange may execute; the
      # other finds its token already spent and drops. Returns the claim
      # with the new token, or nil when fenced out.
      def acquire(claim, now: Time.now.utc)
        token = Dex::Id.generate("whc_")
        won = transition(claim, allowed: %w[processing failed],
          status: "processing", claim_token: token,
          lease_until: now + Dex.configuration.webhook_lease, terminal_at: nil)
        return nil unless won

        claim.merge(token: token)
      end

      # Keeps the caller's lease alive while long-running work executes.
      # Registers the claim with the process-wide Heartbeat scheduler for
      # the duration of the block, then deregisters in ensure. The dedup
      # guarantee is only as strong as the lease — perform running past
      # webhook_lease without renewal would invite a concurrent takeover
      # mid-run.
      def with_heartbeat(claim)
        Heartbeat.register(claim)
        yield
      ensure
        Heartbeat.deregister(claim)
      end

      # A process-wide singleton heartbeat scheduler (the pattern is
      # ActiveRecord's reaper): one background thread renews every
      # registered claim at half the configured lease, instead of one
      # thread per in-flight delivery. Millisecond-scale requests register
      # and deregister before the first tick, so they never renew at all;
      # only genuinely long-running work costs a renewal. Fork-safe: the
      # thread respawns when Process.pid changes (Puma/Sidekiq workers).
      module Heartbeat
        @mutex = Mutex.new
        @cond = ConditionVariable.new
        @claims = {}
        @thread = nil
        @pid = nil

        class << self
          def register(claim)
            @mutex.synchronize do
              was_empty = @claims.empty?
              @claims[claim.object_id] = claim
              ensure_thread
              # Only wake the thread on the empty→non-empty transition, so
              # a burst of registrations does not cut short an interval and
              # cause an eager renew.
              @cond.signal if was_empty
            end
          end

          def deregister(claim)
            @mutex.synchronize { @claims.delete(claim.object_id) }
          end

          # Test seam: stop the thread and clear the registry.
          def shutdown!
            thread = @mutex.synchronize do
              t = @thread
              @thread = nil
              @claims.clear
              t
            end
            thread&.kill
            thread&.join
          end

          private

          def ensure_thread
            return if @thread&.alive? && @pid == Process.pid

            @pid = Process.pid
            @thread = Thread.new { run_loop }
            @thread.name = "dex-webhook-heartbeat" if @thread.respond_to?(:name=)
          end

          def run_loop
            loop do
              @mutex.synchronize do
                @cond.wait(@mutex) while @claims.empty?
                interval = [Dex.configuration.webhook_lease / 2.0, 0.001].max
                @cond.wait(@mutex, interval)
              end
              tick
            end
          end

          def tick
            claims = @mutex.synchronize { @claims.values }
            fenced = claims.reject { |claim| renew_claim(claim) }
            unless fenced.empty?
              @mutex.synchronize { fenced.each { |claim| @claims.delete(claim.object_id) } }
            end
            release_connections(claims)
          end

          def renew_claim(claim)
            Delivery.renew(claim)
          rescue => e
            Dex.warn("Webhook lease heartbeat failed for #{claim[:record].key}: #{e.message}")
            false
          end

          # The tick checks a connection out of each touched store's pool —
          # which may be a separate database or shard — so release exactly
          # those pools' connections instead of waiting for the reaper.
          def release_connections(claims)
            claims.map { |claim| claim[:store] }.uniq.each do |store|
              next if Store.mongoid?(store)
              next unless store.respond_to?(:connection_pool)

              begin
                store.connection_pool.release_connection
              rescue
                nil
              end
            end
          end
        end
      end

      # === Async hand-off ===============================================

      def enqueue(klass, claim, attempt: 1, wait: nil)
        unless klass.name
          raise ArgumentError,
            "Cannot enqueue an anonymous webhook class — the job payload carries the class name."
        end

        options = {}
        queue = klass._webhook_queue
        options[:queue] = queue if queue
        options[:wait] = wait if wait
        job = options.empty? ? Webhook::Job : Webhook::Job.set(**options)
        job.perform_later(
          delivery_key: claim[:record].key,
          claim_token: claim[:token],
          webhook_class: klass.name,
          attempt: attempt
        )
      end

      # === Re-driving from the snapshot =================================

      # The result of a worker-side run: the receiver Outcome plus the
      # execution metadata a :webhook_finished emission needs.
      WorkerRun = Data.define(:outcome, :execution_id, :trace_id, :duration_ms, :actor)

      # Runs a claimed delivery from its persisted snapshot: props are
      # re-extracted and revalidated against the current class contract,
      # identity is restored through the identity contract (default actor
      # from class config; custom actors through principal_loader), and
      # the trace continues from the snapshot dump. Returns a WorkerRun.
      def run_from_claim(klass, claim)
        record = claim[:record]
        snapshot = record.snapshot || {}
        payload = Snapshot.frozen_payload(snapshot)
        execution_id = Dex::Id.generate("wh_")
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        trace_id = nil
        actor = nil

        instance = nil
        exception = nil
        begin
          props = Extraction.extract(klass, payload)
          instance = klass.new(**props)
          instance.instance_variable_set(:@payload, payload)
          instance.instance_variable_set(:@metadata, Metadata.new(
            delivery_id: record.external_id,
            execution_id: execution_id,
            received_at: Snapshot.received_at(snapshot),
            headers: Snapshot.headers(snapshot).freeze
          ))
          instance.instance_variable_set(:@_dex_execution_id, execution_id)

          Dex::Trace.restore(Snapshot.trace(snapshot)) do
            with_restored_identity(klass, snapshot) do
              actor = Dex.actor
              frame = Trace::Frame::External.new(
                id: execution_id, kind: "webhook", target: klass.name, duration_ms: nil
              )
              Dex::Trace.with_frame(frame) do
                trace_id = Dex::Trace.trace_id
                instance.send(:call!)
              end
            end
          end
        rescue Dex::NotAuthorized
          # Identity-restore denial: a decision, not a crash — terminal.
          return WorkerRun.new(outcome: Receiver::Outcome.new(status: :unauthorized),
            execution_id: execution_id, trace_id: trace_id, duration_ms: elapsed_ms(started),
            actor: actor)
        rescue StandardError, NotImplementedError => e
          exception = e
        end

        outcome, _reply = Receiver.classify(instance, exception)
        WorkerRun.new(outcome: outcome, execution_id: execution_id, trace_id: trace_id,
          duration_ms: elapsed_ms(started), actor: actor)
      end

      def elapsed_ms(started)
        ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round(3)
      end

      # Worker-side :webhook_finished — the async twin of the inline
      # receiver's notify_finished, carrying the same value-blind shape
      # plus attempt:. Fires once per worker run (every attempt).
      def notify_worker_finished(klass, claim, run, attempt:)
        record = claim[:record]
        Dex::Instrumentation.notify(:webhook_finished,
          status: run.outcome.status,
          code: run.outcome.code,
          duration_ms: run.duration_ms,
          source: klass._webhook_source,
          route: record.route_value,
          class: klass,
          execution_id: run.execution_id,
          delivery_id: record.external_id,
          trace_id: run.trace_id,
          actor: reduced_actor(run.actor),
          attempt: attempt)
      end

      def reduced_actor(descriptor)
        return nil unless descriptor

        { type: descriptor[:type], id: descriptor[:id] }.compact
      end

      # The identity contract on the worker side: the default actor is
      # reconstructed from trusted class configuration; a custom actor's
      # reduced {type, id} resolves through principal_loader — queued
      # claims never become authority.
      def with_restored_identity(klass, snapshot, &block)
        actor = Snapshot.actor(snapshot)
        if actor
          descriptor = { type: Dex::HashAccess.fetch(actor, :type) }
          id = Dex::HashAccess.fetch(actor, :id)
          descriptor[:id] = id if id
          Dex::Identity.with_restored({ v: 1, descriptor: descriptor },
            operation: klass.name || "Dex::Webhook", &block)
        else
          Dex.with_actor({ type: "webhook", id: klass._webhook_source.to_s }, &block)
        end
      end

      # === Recovery & retention =========================================

      # Idempotent: scans expired leases and failed-with-due-retry rows,
      # re-enqueues async deliveries, re-runs inline ones, and abandons
      # failures past their retry budget. Scheduling policy (cron, your
      # supervisor) is yours.
      def recover(now: Time.now.utc)
        store = store!
        adapter = Store.adapter_for(store)
        stats = { reenqueued: 0, rerun: 0, abandoned: 0, skipped: 0 }

        candidates = adapter.expired_processing(store, now).to_a +
          adapter.due_retries(store, now).to_a
        candidates.each { |record| recover_record(store, adapter, record, now, stats) }

        stats[:abandoned] += sweep_exhausted(store, adapter, now)
        Dex::Instrumentation.notify(:webhook_recovered, **stats)
        stats
      end

      def recover_record(store, adapter, record, now, stats)
        klass = resolve_class(record.webhook_class)
        unless klass
          stats[:skipped] += 1
          return
        end

        token = Dex::Id.generate("whc_")
        taken = adapter.cas_update(store, record.key,
          token: record.claim_token, allowed: TAKEOVER_STATUSES,
          lease: record.lease_until,
          set: Store.safe_attrs(store,
            status: "processing", claim_token: token,
            lease_until: now + Dex.configuration.webhook_lease, terminal_at: nil))
        unless taken
          stats[:skipped] += 1
          return
        end

        claim = { status: :claimed, record: adapter.find(store, record.key),
                  token: token, store: store }
        attempt = claim[:record].attempts.to_i + 1
        if klass._webhook_mode == :async
          enqueue(klass, claim, attempt: attempt)
          stats[:reenqueued] += 1
        else
          run = with_heartbeat(claim) { run_from_claim(klass, claim) }
          finalize(claim, run.outcome)
          notify_terminal_failure(klass, claim, run.outcome, attempt: attempt) \
            if run.outcome.status == :failed
          notify_worker_finished(klass, claim, run, attempt: attempt)
          stats[:rerun] += 1
        end
      end

      # failed rows with no scheduled retry and an exhausted budget are
      # abandoned — they will never be re-driven, and must neither
      # accumulate forever nor vanish before someone can see them.
      def sweep_exhausted(store, adapter, now)
        abandoned = 0
        adapter.exhausted_failures(store).to_a.each do |record|
          klass = resolve_class(record.webhook_class)
          budget = klass&._webhook_retry_config&.fetch(:count, 0) || 0
          next unless record.attempts.to_i > budget

          done = adapter.cas_update(store, record.key,
            token: record.claim_token, allowed: %w[failed],
            set: Store.safe_attrs(store, status: "abandoned", terminal_at: now))
          abandoned += 1 if done
        end
        abandoned
      end

      # Prunes terminal rows past their retention windows: completed and
      # discarded on the standard window, abandoned on the longer one.
      def prune(now: Time.now.utc)
        store = store!
        adapter = Store.adapter_for(store)
        sweep_exhausted(store, adapter, now)
        counts = {
          completed: adapter.prune_terminal(store, %w[completed discarded],
            now - Dex.configuration.webhook_completed_retention),
          abandoned: adapter.prune_terminal(store, %w[abandoned],
            now - Dex.configuration.webhook_abandoned_retention)
        }
        Dex::Instrumentation.notify(:webhook_pruned, **counts)
        counts
      end

      def resolve_class(name)
        return nil unless name

        klass = Object.const_get(name)
        (klass.is_a?(Class) && klass < Dex::Webhook) ? klass : nil
      rescue NameError
        nil
      end
    end
  end
end
