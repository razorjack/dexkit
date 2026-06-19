# frozen_string_literal: true

module Dex
  class Query
    module Filtering
      extend Dex::Concern

      FilterDef = Data.define(:name, :strategy, :column, :columns, :block, :optional)

      module ClassMethods
        def _filter_registry
          parent = superclass.respond_to?(:_filter_registry) ? superclass._filter_registry : {}
          parent.merge(_filter_own)
        end

        def filter(name, strategy = nil, column: nil, columns: nil, &block)
          name = name.to_sym

          if _filter_own.key?(name)
            raise ArgumentError, "Filter :#{name} is already declared."
          end

          unless respond_to?(:literal_properties) && literal_properties.any? { |p| p.name == name }
            raise ArgumentError, "Filter :#{name} requires a prop with the same name."
          end

          if block && (strategy || column || columns)
            raise ArgumentError, "Filter :#{name} cannot combine a block with a strategy, column:, or columns:. " \
                                 "The block owns the filtering logic."
          end

          if column && columns
            raise ArgumentError, "Filter :#{name} cannot combine column: with columns:. " \
                                 "Use column: for a single column, columns: for multi-column OR matching."
          end

          optional = _prop_optional?(name)

          if block
            _filter_own[name] = FilterDef.new(
              name: name, strategy: nil, column: nil, columns: nil, block: block, optional: optional
            )
          elsif columns
            _declare_multi_column_filter(name, strategy, columns, optional)
          else
            _declare_single_column_filter(name, strategy, column, optional)
          end
        end

        def filters
          _filter_registry.keys
        end

        private

        def _declare_single_column_filter(name, strategy, column, optional)
          strategy ||= :eq

          unless Backend::STRATEGIES.include?(strategy)
            raise ArgumentError, "Unknown filter strategy: #{strategy.inspect}. " \
                                 "Valid strategies: #{Backend::STRATEGIES.to_a.inspect}"
          end

          _filter_own[name] = FilterDef.new(
            name: name,
            strategy: strategy,
            column: (column || name).to_sym,
            columns: nil,
            block: nil,
            optional: optional
          )
        end

        def _declare_multi_column_filter(name, strategy, columns, optional)
          unless columns.is_a?(Array) && !columns.empty?
            raise ArgumentError, "Filter :#{name} columns: must be a non-empty array, got #{columns.inspect}."
          end

          unless columns.all? { |c| c.is_a?(Symbol) || c.is_a?(String) }
            raise ArgumentError, "Filter :#{name} columns: entries must be Symbols or Strings, got #{columns.inspect}."
          end

          strategy ||= :eq

          unless Backend::MULTI_COLUMN_STRATEGIES.include?(strategy)
            raise ArgumentError, "Filter :#{name} cannot use strategy #{strategy.inspect} with columns:. " \
                                 "Multi-column OR matching supports #{Backend::MULTI_COLUMN_STRATEGIES.to_a.inspect}. " \
                                 "For negation across columns, use a custom block."
          end

          _filter_own[name] = FilterDef.new(
            name: name,
            strategy: strategy,
            column: nil,
            columns: columns.map(&:to_sym),
            block: nil,
            optional: optional
          )
        end

        def _filter_own
          @_filter_own ||= {}
        end
      end

      private

      def _apply_filters(scope)
        self.class._filter_registry.each_value do |filter_def|
          value = public_send(filter_def.name)

          next if value.nil? && filter_def.optional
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
