# frozen_string_literal: true

module Dex
  class Lifecycle
    class Backend
      def self.detect(model_class)
        if defined?(::ActiveRecord::Base) && model_class < ::ActiveRecord::Base
          adapter_name = model_class.connection.adapter_name
          case adapter_name
          when /sqlite/i then SQLite.new(model_class)
          when /postgres/i, /postgis/i then Postgres.new(model_class)
          when /mysql/i, /trilogy/i then MySQL.new(model_class)
          else
            raise ArgumentError,
              "Dex::Lifecycle does not support ActiveRecord adapter #{adapter_name.inspect}. " \
                "Supported: PostgreSQL, MySQL, SQLite."
          end
        elsif defined?(::Mongoid::Document) && model_class.include?(::Mongoid::Document)
          Mongoid.new(model_class)
        else
          raise ArgumentError,
            "Dex::Lifecycle model #{model_class.name} must inherit from ActiveRecord::Base " \
              "or include Mongoid::Document."
        end
      end

      attr_reader :model_class

      def initialize(model_class)
        @model_class = model_class
      end

      def install_state_field(_model, _column, _initial)
        raise NotImplementedError
      end

      def install_history_field(_model, _column)
        raise NotImplementedError
      end

      def install_flush_hooks(_model)
        raise NotImplementedError
      end

      def install_seed_hook(_model, _column, _initial_state)
        raise NotImplementedError
      end

      def bulk_update_attrs(_state_column, _to_state, _history_column, _entry)
        raise NotImplementedError
      end

      def history_contains_fragment(_scope, _column, _conditions)
        raise NotImplementedError
      end

      # True if the model supports optimistic locking
      def locking_enabled?
        false
      end

      # Re-raised wrapping of adapter-native concurrent-write exceptions.
      def concurrent_save_error?(_error)
        false
      end
    end
  end
end
