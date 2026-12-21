# frozen_string_literal: true

module Dex
  class Query
    module Backend
      STRATEGIES = %i[eq not_eq contains starts_with ends_with gt gte lt lte in not_in].to_set.freeze

      # Strategies allowed with columns: (multi-column OR). Negation strategies
      # are excluded - "NOT across columns" is ambiguous (neither matches vs
      # not both), so authors must spell those out with a custom block.
      MULTI_COLUMN_STRATEGIES = %i[eq contains starts_with ends_with in gt gte lt lte].to_set.freeze

      module ActiveRecordAdapter
        module_function

        def apply(scope, strategy, column, value)
          scope.where(node(scope.arel_table, strategy, column, value))
        end

        def apply_any(scope, strategy, columns, value)
          table = scope.arel_table
          combined = columns.map { |column| node(table, strategy, column, value) }.reduce(:or)
          scope.where(combined)
        end

        def node(table, strategy, column, value)
          col = table[column]

          case strategy
          when :eq
            col.eq(value)
          when :not_eq
            col.not_eq(value)
          when :in
            col.in(value)
          when :not_in
            col.not_in(value)
          when :contains
            col.matches("%#{sanitize_like(value)}%", "\\")
          when :starts_with
            col.matches("#{sanitize_like(value)}%", "\\")
          when :ends_with
            col.matches("%#{sanitize_like(value)}", "\\")
          when :gt
            col.gt(value)
          when :gte
            col.gteq(value)
          when :lt
            col.lt(value)
          when :lte
            col.lteq(value)
          else
            raise ArgumentError, "Unknown strategy: #{strategy.inspect}"
          end
        end

        def sanitize_like(value)
          ActiveRecord::Base.sanitize_sql_like(value.to_s)
        end
      end

      module MongoidAdapter
        module_function

        def apply(scope, strategy, column, value)
          scope.where(selector(strategy, column, value))
        end

        def apply_any(scope, strategy, columns, value)
          scope.any_of(*columns.map { |column| selector(strategy, column, value) })
        end

        def selector(strategy, column, value)
          case strategy
          when :eq
            { column => value }
          when :not_eq
            { column.ne => value }
          when :in
            { column.in => Array(value) }
          when :not_in
            { column.nin => Array(value) }
          when :contains
            { column => /#{Regexp.escape(value.to_s)}/i }
          when :starts_with
            { column => /\A#{Regexp.escape(value.to_s)}/i }
          when :ends_with
            { column => /#{Regexp.escape(value.to_s)}\z/i }
          when :gt
            { column.gt => value }
          when :gte
            { column.gte => value }
          when :lt
            { column.lt => value }
          when :lte
            { column.lte => value }
          else
            raise ArgumentError, "Unknown strategy: #{strategy.inspect}"
          end
        end
      end

      module_function

      # Security-grade scope intersection: rows in base AND in scoped.
      #
      # ActiveRecord's merge is last-writer-wins on conflicting predicates
      # over the same column — base.where(role: "admin").merge(
      # other.where(role: "user")) silently drops the base predicate. Fatal
      # when `scoped` carries authority (an authorization bridge scope), so
      # AR intersects through a primary-key subquery instead. Any
      # pre-existing select on the inner relation is replaced, not appended
      # — a stray select list would corrupt the subquery. Mongoid uses an
      # explicit $and, which MongoDB applies conjunctively even for
      # repeated fields.
      def intersect_scopes(base, scoped)
        base = normalize_scope(base)
        scoped = normalize_scope(scoped)

        [base, scoped].each do |scope|
          next if scope.respond_to?(:klass)

          raise ArgumentError,
            "intersect_scopes expects queryable scopes (ActiveRecord relation " \
            "or Mongoid criteria), got #{scope.class}."
        end

        unless base.klass == scoped.klass
          raise ArgumentError, "Scope model mismatch: expected #{base.klass}, got #{scoped.klass}."
        end

        if mongoid_scope?(base)
          # `none` lives on the criteria, not in its selector.
          return base.none if scoped.empty_and_chainable?

          return base.and(scoped.selector)
        end

        primary_key = base.klass.primary_key
        if primary_key.is_a?(Array)
          raise ArgumentError,
            "intersect_scopes does not support composite primary keys " \
            "(#{base.klass} has primary key #{primary_key.inspect})."
        end

        base.where(primary_key => scoped.unscope(:select).select(primary_key))
      end

      def apply_strategy(scope, strategy, column, value)
        scope = normalize_scope(scope)
        adapter = mongoid_scope?(scope) ? MongoidAdapter : ActiveRecordAdapter
        adapter.apply(scope, strategy, column, value)
      end

      def apply_any_strategy(scope, strategy, columns, value)
        scope = normalize_scope(scope)
        adapter = mongoid_scope?(scope) ? MongoidAdapter : ActiveRecordAdapter
        adapter.apply_any(scope, strategy, columns, value)
      end

      def adapter_for(scope)
        mongoid_scope?(normalize_scope(scope)) ? MongoidAdapter : ActiveRecordAdapter
      end

      def mongoid_scope?(scope)
        defined?(Mongoid::Criteria) ? scope.is_a?(Mongoid::Criteria) : false
      end

      def normalize_scope(scope)
        scope = scope.all if scope.is_a?(Class) && scope.respond_to?(:all)
        return scope unless defined?(Mongoid::Criteria)
        return scope if scope.is_a?(Mongoid::Criteria)

        criteria = scope.criteria if scope.respond_to?(:criteria)
        criteria.is_a?(Mongoid::Criteria) ? criteria : scope
      rescue NoMethodError
        scope
      end
    end
  end
end
