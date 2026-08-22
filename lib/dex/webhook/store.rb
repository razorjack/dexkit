# frozen_string_literal: true

module Dex
  class Webhook
    # Storage adapters for the WebhookDelivery protocol. The store is any
    # ActiveRecord or Mongoid model class with the delivery columns; the
    # adapter is detected from the class, mirroring Dex::Query::Backend.
    # Every conditional write is compare-and-swap on claim_token — the
    # fencing token — so a stalled owner can never overwrite a new
    # owner's outcome.
    module Store
      module_function

      def adapter_for(store)
        return store if store.is_a?(Memory)

        mongoid?(store) ? MongoidAdapter : ActiveRecordAdapter
      end

      def mongoid?(store)
        return false if store.is_a?(Memory)

        defined?(Mongoid::Document) && store.include?(Mongoid::Document)
      end

      # Drops attributes the store has no column/field for — the
      # safe_attributes pattern: optional columns degrade gracefully.
      def safe_attrs(store, attrs)
        known = column_names(store)
        attrs.select { |key, _| known.include?(key.to_s) }
      end

      def column_names(store)
        if mongoid?(store)
          store.fields.keys.to_set
        else
          store.column_names.to_set
        end
      end

      module ActiveRecordAdapter
        module_function

        # Atomic unique insert. Returns the record, or nil on a key
        # collision.
        def insert(store, attrs)
          store.create!(attrs)
        rescue ActiveRecord::RecordNotUnique
          nil
        end

        def find(store, key)
          store.where(key: key).first
        end

        # Compare-and-swap: the update applies only while the row still
        # carries `token` and one of the allowed statuses — and, when a
        # lease observation is given, only while lease_until is still the
        # observed value (a renewal between observing an expired lease and
        # taking it over must lose the race). Returns true when this
        # caller won.
        def cas_update(store, key, token:, allowed:, set:, lease: :any)
          set = set.merge("updated_at" => Time.now.utc) if store.column_names.include?("updated_at")
          scope = store.where(key: key, claim_token: token, status: allowed)
          scope = scope.where(lease_until: lease) unless lease == :any
          scope.update_all(set) == 1
        end

        def expired_processing(store, now)
          store.where(status: "processing").where(store.arel_table[:lease_until].lteq(now))
        end

        def due_retries(store, now)
          store.where(status: "failed").where(store.arel_table[:next_retry_at].lteq(now))
        end

        def exhausted_failures(store)
          store.where(status: "failed", next_retry_at: nil)
        end

        def prune_terminal(store, statuses, cutoff)
          store.where(status: statuses).where(store.arel_table[:terminal_at].lteq(cutoff)).delete_all
        end
      end

      module MongoidAdapter
        module_function

        def insert(store, attrs)
          store.create!(attrs)
        rescue Mongo::Error::OperationFailure => e
          raise unless e.message.include?("E11000")

          nil
        end

        def find(store, key)
          store.where(key: key).first
        end

        def cas_update(store, key, token:, allowed:, set:, lease: :any)
          scope = store.where(:key => key, :claim_token => token, :status.in => allowed)
          scope = scope.where(lease_until: lease) unless lease == :any
          result = scope.update_all(set.transform_keys(&:to_sym))
          modified = result.respond_to?(:modified_count) ? result.modified_count : result
          modified == 1
        end

        def expired_processing(store, now)
          store.where(:status => "processing", :lease_until.lte => now)
        end

        def due_retries(store, now)
          store.where(:status => "failed", :next_retry_at.lte => now)
        end

        def exhausted_failures(store)
          store.where(status: "failed", next_retry_at: nil)
        end

        def prune_terminal(store, statuses, cutoff)
          store.where(:status.in => statuses, :terminal_at.lte => cutoff).delete_all
        end
      end
    end
  end
end

require_relative "store/memory"
