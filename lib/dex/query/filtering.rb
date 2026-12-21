# frozen_string_literal: true

module Dex
  class Query
    module Filtering
      extend Dex::Concern

      FilterDef = Data.define(:name, :strategy, :column, :columns, :block)

      # Validates a filter, sort, or column name and returns it as a Symbol.
      def self.name!(klass, subject, value)
        named = (value.is_a?(Symbol) || value.is_a?(String)) && !value.to_s.strip.empty?
        unless named
          raise ArgumentError,
            "#{Dex.label(klass)} #{subject} must be a non-blank Symbol or String, got #{value.inspect}."
        end

        value.to_sym
      end

      module ClassMethods
        def _filter_registry
          parent = superclass.respond_to?(:_filter_registry) ? superclass._filter_registry : {}
          parent.merge(_filter_own)
        end

        def filter(name, strategy = nil, column: nil, columns: nil, &block)
          name = Filtering.name!(self, "filter name", name)

          if _filter_own.key?(name)
            raise ArgumentError, "Filter :#{name} is already declared."
          end

          unless literal_properties.any? { |p| p.name == name }
            raise ArgumentError, "Filter :#{name} requires a prop with the same name."
          end

          if block && (!strategy.nil? || !column.nil? || !columns.nil?)
            raise ArgumentError, "Filter :#{name} cannot combine a block with a strategy, column:, or columns:. " \
                                 "The block owns the filtering logic."
          end

          if !column.nil? && !columns.nil?
            raise ArgumentError, "Filter :#{name} cannot combine column: with columns:. " \
                                 "Use column: for a single column, columns: for multi-column OR matching."
          end

          strategy = :eq if strategy.nil? && !block
          _filter_own[name] = if block
            FilterDef.new(name: name, strategy: nil, column: nil, columns: nil, block: block)
          elsif !columns.nil?
            _multi_column_filter(name, strategy, columns)
          else
            _single_column_filter(name, strategy, column)
          end
        end

        def filters
          _filter_registry.keys
        end

        private

        def _single_column_filter(name, strategy, column)
          unless Backend::STRATEGIES.include?(strategy)
            raise ArgumentError, "Unknown filter strategy: #{strategy.inspect}. " \
                                 "Valid strategies: #{Backend::STRATEGIES.to_a.inspect}"
          end

          column = column.nil? ? name : Filtering.name!(self, "filter :#{name} column:", column)
          FilterDef.new(name: name, strategy: strategy, column: column, columns: nil, block: nil)
        end

        def _multi_column_filter(name, strategy, columns)
          unless columns.is_a?(Array) && !columns.empty?
            raise ArgumentError, "Filter :#{name} columns: must be a non-empty array, got #{columns.inspect}."
          end

          unless columns.all? { |c| (c.is_a?(Symbol) || c.is_a?(String)) && !c.to_s.strip.empty? }
            raise ArgumentError, "Filter :#{name} columns: entries must be non-blank Symbols or Strings, " \
                                 "got #{columns.inspect}."
          end

          unless Backend::MULTI_COLUMN_STRATEGIES.include?(strategy)
            raise ArgumentError, "Filter :#{name} cannot use strategy #{strategy.inspect} with columns:. " \
                                 "Multi-column OR matching supports #{Backend::MULTI_COLUMN_STRATEGIES.to_a.inspect}. " \
                                 "For negation across columns, use a custom block."
          end

          FilterDef.new(name: name, strategy: strategy, column: nil, columns: columns.map(&:to_sym).freeze, block: nil)
        end

        def _filter_own
          @_filter_own ||= {}
        end
      end

      private

      # A nil value skips the filter when the effective prop is nilable,
      # so a subclass that makes an inherited prop optional also makes
      # the inherited filter optional. For an optional prop, an empty Array
      # or Set skips the filter too: a multi-select with nothing chosen
      # means "no constraint". A required prop's empty list reaches the
      # block, which decides what it means.
      def _apply_filters(scope)
        self.class._filter_registry.each_value do |filter_def|
          value = PropsSetup.read(self, filter_def.name)
          optional = self.class.send(:_prop_optional?, filter_def.name)

          next if value.nil? && optional
          next if optional && (value.is_a?(Array) || value.is_a?(Set)) && value.empty?
          next if (filter_def.strategy == :in || filter_def.strategy == :not_in) && value.respond_to?(:empty?) && value.empty?

          result = if filter_def.block
            instance_exec(scope, value, &filter_def.block)
          elsif filter_def.columns
            Backend.apply_any_strategy(scope, filter_def.strategy, filter_def.columns, value)
          else
            Backend.apply_strategy(scope, filter_def.strategy, filter_def.column, value)
          end

          scope = result unless result.nil?
        end

        scope
      end
    end
  end
end
