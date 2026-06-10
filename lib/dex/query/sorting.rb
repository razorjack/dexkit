# frozen_string_literal: true

module Dex
  class Query
    module Sorting
      extend Dex::Concern

      SortDef = Data.define(:name, :custom, :block)

      # Splits a sort value into [bare_name, descending?].
      def self.parse(value)
        desc = value.start_with?("-")
        [value.delete_prefix("-").to_sym, desc]
      end

      def self.valid?(klass, value)
        bare, desc = parse(value)
        sort_def = klass._sort_registry[bare]
        !sort_def.nil? && !(desc && sort_def.custom)
      end

      def self.validate!(klass, value)
        bare, desc = parse(value)
        sort_def = klass._sort_registry[bare]

        unless sort_def
          raise ArgumentError, "Unknown sort: #{bare.inspect}. Valid sorts: #{klass._sort_registry.keys.inspect}"
        end

        if desc && sort_def.custom
          raise ArgumentError, "Custom sorts cannot use the \"-\" prefix."
        end
      end

      module ClassMethods
        def _sort_registry
          parent = superclass.respond_to?(:_sort_registry) ? superclass._sort_registry : {}
          parent.merge(_sort_own)
        end

        def _sort_default
          return @_sort_default if defined?(@_sort_default)

          superclass.respond_to?(:_sort_default) ? superclass._sort_default : nil
        end

        def sort(*columns, default: nil, &block)
          if block
            raise ArgumentError, "Block sort requires exactly one column name." unless columns.size == 1

            name = columns.first.to_sym

            if _sort_own.key?(name)
              raise ArgumentError, "Sort :#{name} is already declared."
            end

            _sort_own[name] = SortDef.new(name: name, custom: true, block: block)
          elsif columns.empty?
            raise ArgumentError, "sort requires at least one column name or a default:." if default.nil?
          else
            columns.each do |col|
              col = col.to_sym

              if _sort_own.key?(col)
                raise ArgumentError, "Sort :#{col} is already declared."
              end

              _sort_own[col] = SortDef.new(name: col, custom: false, block: nil)
            end
          end

          if default
            if defined?(@_sort_default) && @_sort_default
              raise ArgumentError, "Default sort is already set to #{@_sort_default.inspect}."
            end

            bare = default.to_s.delete_prefix("-").to_sym
            unless _sort_registry.key?(bare)
              raise ArgumentError, "Default sort references unknown sort: #{bare.inspect}."
            end

            if default.to_s.start_with?("-") && _sort_registry[bare].custom
              raise ArgumentError, "Custom sorts cannot use the \"-\" prefix."
            end

            @_sort_default = default.to_s
          end
        end

        def sorts
          _sort_registry.keys
        end

        private

        def _sort_own
          @_sort_own ||= {}
        end
      end

      private

      def _apply_sort(scope)
        sort_value = _current_sort
        return scope unless sort_value

        # Validated at construction (new) or declaration (default:).
        bare, desc = Sorting.parse(sort_value)
        sort_def = self.class._sort_registry[bare]

        if sort_def.custom
          instance_exec(scope, &sort_def.block)
        else
          scope.order(bare => desc ? :desc : :asc)
        end
      end
    end
  end
end
