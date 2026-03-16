# frozen_string_literal: true

module Dex
  class Operation
    module RecordBackend
      def self.for(record_class)
        return nil unless record_class

        if defined?(ActiveRecord::Base) && record_class < ActiveRecord::Base
          ActiveRecordAdapter.new(record_class)
        elsif defined?(Mongoid::Document) && record_class.include?(Mongoid::Document)
          MongoidAdapter.new(record_class)
        else
          raise ArgumentError, "record_class must inherit from ActiveRecord::Base or include Mongoid::Document"
        end
      end

      class Base
        attr_reader :record_class

        def initialize(record_class)
          @record_class = record_class
        end

        def create_record(attributes)
          record_class.create!(safe_attributes(attributes))
        end

        def find_record(id)
          record_class.find(id)
        end

        def update_record(id, attributes)
          record_class.find(id).update!(safe_attributes(attributes))
        end

        def find_by_once_key(key)
          raise NotImplementedError
        end

        def find_expired_once_key(key)
          raise NotImplementedError
        end

        def find_pending_once_key(key)
          raise NotImplementedError
        end

        def update_record_by_once_key(key, **attributes)
          raise NotImplementedError
        end

        def unique_constraint_error?(exception)
          raise NotImplementedError
        end

        def safe_attributes(attributes)
          attributes.select { |key, _| has_field?(key.to_s) }
        end

        def missing_fields(*fields)
          fields.flatten.uniq.reject { |field_name| has_field?(field_name) }
        end

        def ensure_fields!(*fields, feature:)
          missing = missing_fields(*fields)
          return if missing.empty?

          raise ArgumentError,
            "Dex record_class #{record_class} is missing required attributes for #{feature}: #{missing.join(", ")}. " \
            "Define these attributes on #{record_class} or disable #{feature}."
        end

        def has_field?(field_name)
          raise NotImplementedError
        end
      end
    end
  end
end

require_relative "record_backend/active_record_adapter"
require_relative "record_backend/mongoid_adapter"
