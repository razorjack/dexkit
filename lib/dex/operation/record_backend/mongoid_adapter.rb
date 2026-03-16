# frozen_string_literal: true

module Dex
  class Operation
    module RecordBackend
      class MongoidAdapter < Base
        def find_by_once_key(key)
          now = Time.now
          record_class.where(
            :once_key => key,
            :status.in => %w[completed error]
          ).and(
            record_class.or(
              { once_key_expires_at: nil },
              { :once_key_expires_at.gte => now }
            )
          ).first
        end

        def find_expired_once_key(key)
          return nil unless has_field?("once_key_expires_at")

          record_class.where(
            :once_key => key,
            :status.in => %w[completed error],
            :once_key_expires_at.ne => nil,
            :once_key_expires_at.lt => Time.now
          ).first
        end

        def find_pending_once_key(key)
          record_class.where(:once_key => key, :status.in => %w[pending running]).first
        end

        def update_record_by_once_key(key, **attributes)
          record = record_class.where(:once_key => key, :status.in => %w[completed error]).first
          record&.update!(safe_attributes(attributes))
        end

        def unique_constraint_error?(exception)
          defined?(Mongo::Error::OperationFailure) &&
            exception.is_a?(Mongo::Error::OperationFailure) &&
            exception.code == 11_000
        end

        def has_field?(field_name)
          field_name = field_name.to_s
          record_class.fields.key?(field_name) || (field_name == "id" && record_class.fields.key?("_id"))
        end
      end
    end
  end
end
