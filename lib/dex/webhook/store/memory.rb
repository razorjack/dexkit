# frozen_string_literal: true

module Dex
  class Webhook
    module Store
      # An instantiable in-memory WebhookDelivery store for tests - it
      # lets you unit-test dedup-declaring and async webhooks without a
      # migrated ActiveRecord/Mongoid table:
      #
      #   Dex.configuration.webhook_store = Dex::Webhook::Store::Memory.new
      #
      # It is test infrastructure, NOT a production store: state lives in a
      # single process's memory and vanishes on restart, so it provides no
      # durability, no cross-process claims, and no recovery after a crash.
      # A real deployment must back the claim protocol with the generated
      # ActiveRecord or Mongoid model.
      #
      # The instance is both the store and its own adapter (Store.adapter_for
      # returns it unchanged) and implements the full delivery-store
      # contract. Reads return immutable Record snapshots, so a caller's
      # observed lease can go stale under a concurrent renewal exactly as
      # it would against a real database. Thread-safe: the heartbeat renews
      # from another thread while work runs.
      class Memory
        COLUMNS = %i[
          key external_id source webhook_class route_value status claim_token
          lease_until attempts next_retry_at snapshot code error_class error_message
          received_at terminal_at
        ].freeze

        COLUMN_NAMES = COLUMNS.map(&:to_s).to_set.freeze

        # Immutable read snapshot of a delivery row.
        Record = Data.define(*COLUMNS)

        # Relation stand-in supporting the subset of the query surface the
        # protocol and the conformance suite exercise.
        class Relation
          def initialize(store, conditions)
            @store = store
            @conditions = conditions
          end

          def first = @store.send(:match, @conditions).first
          def to_a = @store.send(:match, @conditions)
          def count = @store.send(:match, @conditions).size
          def update_all(attrs) = @store.send(:update_matching, @conditions, attrs)
        end

        def initialize
          @rows = {}
          @mutex = Mutex.new
        end

        def clear!
          @mutex.synchronize { @rows.clear }
        end

        def column_names = COLUMN_NAMES

        def where(**conditions)
          Relation.new(self, conditions)
        end

        # === Adapter contract (first arg is the store - self - and ignored) ===

        def insert(_store, attrs)
          @mutex.synchronize do
            key = fetch(attrs, :key)
            return nil if @rows.key?(key)

            row = blank_row.merge(symbolize(attrs))
            @rows[key] = row
            record_for(row)
          end
        end

        def find(_store, key)
          @mutex.synchronize do
            row = @rows[key]
            row ? record_for(row) : nil
          end
        end

        def cas_update(_store, key, token:, allowed:, set:, lease: :any)
          @mutex.synchronize do
            row = @rows[key]
            return false unless row
            return false unless row[:claim_token] == token
            return false unless allowed.map(&:to_s).include?(row[:status].to_s)
            return false unless lease == :any || same_time?(row[:lease_until], lease)

            row.merge!(symbolize(set))
            true
          end
        end

        def expired_processing(_store, now)
          @mutex.synchronize do
            @rows.values
              .select { |row| row[:status].to_s == "processing" && lte?(row[:lease_until], now) }
              .map { |row| record_for(row) }
          end
        end

        def due_retries(_store, now)
          @mutex.synchronize do
            @rows.values
              .select { |row| row[:status].to_s == "failed" && lte?(row[:next_retry_at], now) }
              .map { |row| record_for(row) }
          end
        end

        def exhausted_failures(_store)
          @mutex.synchronize do
            @rows.values
              .select { |row| row[:status].to_s == "failed" && row[:next_retry_at].nil? }
              .map { |row| record_for(row) }
          end
        end

        def prune_terminal(_store, statuses, cutoff)
          @mutex.synchronize do
            targets = @rows.select do |_key, row|
              statuses.map(&:to_s).include?(row[:status].to_s) &&
                row[:terminal_at] && lte?(row[:terminal_at], cutoff)
            end
            targets.each_key { |key| @rows.delete(key) }
            targets.size
          end
        end

        private

        def match(conditions)
          @mutex.synchronize do
            @rows.values
              .select { |row| conditions.all? { |field, value| row[field.to_sym] == value } }
              .map { |row| record_for(row) }
          end
        end

        def update_matching(conditions, attrs)
          @mutex.synchronize do
            matched = @rows.values.select do |row|
              conditions.all? { |field, value| row[field.to_sym] == value }
            end
            matched.each { |row| row.merge!(symbolize(attrs)) }
            matched.size
          end
        end

        def blank_row
          COLUMNS.to_h { |column| [column, nil] }.merge(attempts: 0)
        end

        def record_for(row)
          Record.new(**COLUMNS.to_h { |column| [column, row[column]] })
        end

        def symbolize(attrs)
          attrs.each_with_object({}) do |(key, value), result|
            sym = key.to_sym
            result[sym] = value if COLUMNS.include?(sym)
          end
        end

        def fetch(attrs, key)
          attrs[key] || attrs[key.to_s]
        end

        def same_time?(a, b)
          return a == b unless a.respond_to?(:to_time) && b.respond_to?(:to_time)

          a.to_time.to_r == b.to_time.to_r
        end

        def lte?(value, cutoff)
          return false unless value

          value.to_time <= cutoff
        end
      end
    end
  end
end
