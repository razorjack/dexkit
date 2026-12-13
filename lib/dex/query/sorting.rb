# frozen_string_literal: true

module Dex
  class Query
    module Sorting
      extend Dex::Concern

      SortDef = Data.define(:name, :custom, :block, :tiebreak, :accepts_direction)
      EMPTY_TIEBREAK = [].freeze

      # Splits a sort value into [bare_name, descending?].
      def self.parse(value)
        desc = value.start_with?("-")
        [value.delete_prefix("-").to_sym, desc]
      end

      def self.valid?(klass, value)
        bare, desc = parse(value)
        sort_def = klass._sort_registry[bare]
        return false if sort_def.nil?

        !(desc && sort_def.custom && !sort_def.accepts_direction)
      end

      def self.validate!(klass, value)
        bare, desc = parse(value)
        sort_def = klass._sort_registry[bare]

        unless sort_def
          raise ArgumentError, "Unknown sort: #{bare.inspect}. Valid sorts: #{klass._sort_registry.keys.inspect}"
        end

        if desc && sort_def.custom && !sort_def.accepts_direction
          raise ArgumentError, _dash_on_custom_message(bare)
        end
      end

      # A custom sort block opts into the "-" prefix by declaring a second
      # positional parameter - it receives (scope, descending?).
      def self.block_accepts_direction?(block)
        block.parameters.count { |type, _| type == :req || type == :opt } >= 2
      end

      def self.tiebreak_columns(value)
        return EMPTY_TIEBREAK if value.nil?

        entries = value.is_a?(Array) ? value : [value]
        entries.map do |entry|
          unless entry.is_a?(Symbol) || entry.is_a?(String)
            raise ArgumentError, "`then:` entries must be Symbols or Strings, got #{entry.inspect}."
          end

          entry.to_sym
        end.freeze
      end

      def self._dash_on_custom_message(name)
        "Custom sorts cannot use the \"-\" prefix unless the block opts into direction. " \
          "Declare it with two parameters: sort(:#{name}) { |scope, descending| ... }."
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

        def sort(*columns, default: nil, then: nil, &block)
          tiebreak = binding.local_variable_get(:then)

          if block
            _declare_block_sort(columns, tiebreak, block)
          elsif columns.empty?
            unless tiebreak.nil?
              raise ArgumentError, "`then:` requires a sort column. Declare it as `sort :column, then: ...`."
            end

            raise ArgumentError, "sort requires at least one column name or a default:." if default.nil?
          else
            _declare_column_sorts(columns, tiebreak)
          end

          _set_sort_default(default) if default
        end

        def sorts
          _sort_registry.keys
        end

        private

        def _declare_block_sort(columns, tiebreak, block)
          raise ArgumentError, "Block sort requires exactly one column name." unless columns.size == 1

          name = columns.first.to_sym

          unless tiebreak.nil?
            raise ArgumentError, "Sort :#{name} cannot combine `then:` with a block. The block owns the full ordering."
          end

          if _sort_own.key?(name)
            raise ArgumentError, "Sort :#{name} is already declared."
          end

          _sort_own[name] = SortDef.new(
            name: name,
            custom: true,
            block: block,
            tiebreak: EMPTY_TIEBREAK,
            accepts_direction: Sorting.block_accepts_direction?(block)
          )
        end

        def _declare_column_sorts(columns, tiebreak)
          if !tiebreak.nil? && columns.size > 1
            raise ArgumentError, "`then:` requires exactly one primary sort column, got #{columns.size}. " \
                                 "Declare separate sorts if each needs its own tiebreak."
          end

          tiebreak_cols = Sorting.tiebreak_columns(tiebreak)

          columns.each do |col|
            col = col.to_sym

            if _sort_own.key?(col)
              raise ArgumentError, "Sort :#{col} is already declared."
            end

            _sort_own[col] = SortDef.new(
              name: col,
              custom: false,
              block: nil,
              tiebreak: tiebreak_cols,
              accepts_direction: false
            )
          end
        end

        def _set_sort_default(default)
          if defined?(@_sort_default) && @_sort_default
            raise ArgumentError, "Default sort is already set to #{@_sort_default.inspect}."
          end

          bare = default.to_s.delete_prefix("-").to_sym
          sort_def = _sort_registry[bare]
          unless sort_def
            raise ArgumentError, "Default sort references unknown sort: #{bare.inspect}."
          end

          if default.to_s.start_with?("-") && sort_def.custom && !sort_def.accepts_direction
            raise ArgumentError, Sorting._dash_on_custom_message(bare)
          end

          @_sort_default = Dex::Deep.frozen_copy(default.to_s)
        end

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
          if sort_def.accepts_direction
            instance_exec(scope, desc, &sort_def.block)
          else
            instance_exec(scope, &sort_def.block)
          end
        else
          dir = desc ? :desc : :asc
          order = { bare => dir }
          sort_def.tiebreak.each { |col| order[col] = dir }
          scope.order(order)
        end
      end
    end
  end
end
