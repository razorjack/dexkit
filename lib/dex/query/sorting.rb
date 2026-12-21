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
          named = (entry.is_a?(Symbol) || entry.is_a?(String)) && !entry.to_s.strip.empty?
          unless named
            raise ArgumentError, "`then:` entries must be non-blank Symbols or Strings, got #{entry.inspect}."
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

        # Builds every sort the declaration adds and validates the default
        # against them before registering anything, so a rejected
        # declaration leaves the registry and default unchanged.
        def sort(*columns, default: nil, then: nil, &block)
          tiebreak = binding.local_variable_get(:then)
          names = columns.map { |column| _sort_name!(column) }
          _validate_default_type!(default)

          additions = if block
            _block_sort(names, tiebreak, block)
          elsif names.empty?
            unless tiebreak.nil?
              raise ArgumentError, "`then:` requires a sort column. Declare it as `sort :column, then: ...`."
            end

            raise ArgumentError, "sort requires at least one column name or a default:." if default.nil?

            {}
          else
            _column_sorts(names, tiebreak)
          end

          registry = _sort_registry.merge(additions)
          if default.nil?
            _validate_kept_default!(registry, additions)
          else
            default = _checked_sort_default(default, registry)
          end

          _sort_own.merge!(additions)
          @_sort_default = default unless default.nil?
        end

        def sorts
          _sort_registry.keys
        end

        private

        def _sort_name!(column)
          name = Filtering.name!(self, "sort name", column)
          return name unless name.start_with?("-")

          raise ArgumentError,
            "#{Dex.label(self)} sort name #{column.inspect} must not start with \"-\". The \"-\" prefix " \
            "requests descending order at call time; declare the bare name, e.g. sort :#{name.to_s.delete_prefix("-")}."
        end

        def _validate_default_type!(default)
          return if default.nil?
          return if (default.is_a?(Symbol) || default.is_a?(String)) && !default.to_s.delete_prefix("-").strip.empty?

          raise ArgumentError,
            "#{Dex.label(self)} sort default: must name a declared sort as a Symbol or String " \
            "(prefix with \"-\" for descending), got #{default.inspect}."
        end

        def _block_sort(names, tiebreak, block)
          raise ArgumentError, "Block sort requires exactly one column name." unless names.size == 1

          name = names.first

          unless tiebreak.nil?
            raise ArgumentError, "Sort :#{name} cannot combine `then:` with a block. The block owns the full ordering."
          end

          _reject_declared_sorts!(names)

          {
            name => SortDef.new(
              name: name,
              custom: true,
              block: block,
              tiebreak: EMPTY_TIEBREAK,
              accepts_direction: Sorting.block_accepts_direction?(block)
            )
          }
        end

        def _column_sorts(names, tiebreak)
          if !tiebreak.nil? && names.size > 1
            raise ArgumentError, "`then:` requires exactly one primary sort column, got #{names.size}. " \
                                 "Declare separate sorts if each needs its own tiebreak."
          end

          tiebreak_cols = Sorting.tiebreak_columns(tiebreak)
          _reject_declared_sorts!(names)

          names.to_h do |name|
            [name, SortDef.new(name: name, custom: false, block: nil, tiebreak: tiebreak_cols, accepts_direction: false)]
          end
        end

        def _reject_declared_sorts!(names)
          duplicate = names.find { |name| names.count(name) > 1 }
          raise ArgumentError, "Sort :#{duplicate} is listed more than once." if duplicate

          declared = names.find { |name| _sort_own.key?(name) }
          raise ArgumentError, "Sort :#{declared} is already declared." if declared
        end

        def _checked_sort_default(default, registry)
          if defined?(@_sort_default) && @_sort_default
            raise ArgumentError, "Default sort is already set to #{@_sort_default.inspect}."
          end

          token = default.to_s
          problem = _sort_default_problem(token, registry)
          raise ArgumentError, problem if problem

          Dex::Deep.frozen_copy(token)
        end

        # A sort that replaces the one the effective default (inherited or
        # this class's own) refers to must keep that default valid. To
        # change both, pass default: in the same declaration, or set the
        # new default first.
        def _validate_kept_default!(registry, additions)
          current = _sort_default
          return if current.nil? || additions.empty?

          problem = _sort_default_problem(current, registry)
          return unless problem

          raise ArgumentError,
            "#{Dex.label(self)} redeclares sort #{additions.keys.map(&:inspect).join(", ")}, which " \
            "invalidates the default sort #{current.inspect}: #{problem} Pass a valid default: in the " \
            "same declaration, or declare `sort default: ...` before it."
        end

        def _sort_default_problem(token, registry)
          bare = token.delete_prefix("-").to_sym
          sort_def = registry[bare]
          return "Default sort references unknown sort: #{bare.inspect}." unless sort_def
          return unless token.start_with?("-") && sort_def.custom && !sort_def.accepts_direction

          Sorting._dash_on_custom_message(bare)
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
          # The requested sort replaces any order the scope block applied.
          # Appending to it would leave the requested column as a tiebreak.
          dir = desc ? :desc : :asc
          order = { bare => dir }
          sort_def.tiebreak.each { |col| order[col] = dir }
          scope.reorder(order)
        end
      end
    end
  end
end
