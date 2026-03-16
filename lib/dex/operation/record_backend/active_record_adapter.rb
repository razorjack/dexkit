# frozen_string_literal: true

module Dex
  class Operation
    module RecordBackend
      class ActiveRecordAdapter < Base
        def initialize(record_class)
          super
          @column_set = record_class.column_names.to_set
        end

        def find_by_once_key(key)
          scope = record_class.where(once_key: key, status: %w[completed error])
          scope = scope.where("once_key_expires_at IS NULL OR once_key_expires_at >= ?", Time.now) if has_field?("once_key_expires_at")
          scope.first
        end

        def find_expired_once_key(key)
          return nil unless has_field?("once_key_expires_at")

          record_class
            .where(once_key: key, status: %w[completed error])
            .where("once_key_expires_at IS NOT NULL AND once_key_expires_at < ?", Time.now)
            .first
        end

        def find_pending_once_key(key)
          record_class.where(once_key: key, status: %w[pending running]).first
        end

        def update_record_by_once_key(key, **attributes)
          record = record_class.where(once_key: key, status: %w[completed error]).first
          record&.update!(safe_attributes(attributes))
        end

        def unique_constraint_error?(exception)
          defined?(ActiveRecord::RecordNotUnique) && exception.is_a?(ActiveRecord::RecordNotUnique)
        end

        def has_field?(field_name)
          @column_set.include?(field_name.to_s)
        end
      end
    end
  end
end
