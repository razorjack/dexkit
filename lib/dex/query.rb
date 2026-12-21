# frozen_string_literal: true

require "active_model"

require_relative "query/backend"
require_relative "query/export"
require_relative "query/filtering"
require_relative "query/sorting"
require_relative "query/param_coercion"

module Dex
  class Query
    # to_model, to_key, to_param, and to_partial_path back ActiveModel
    # form binding — a prop with one of those names would silently break
    # form_with and URL generation.
    RESERVED_PROP_NAMES = %i[
      scope sort sort_name sort_direction resolve call with from_params to_params param_key
      to_model to_key to_param to_partial_path
    ].to_set.freeze

    # Default for scope:, so that an explicit nil is distinguishable from
    # an omitted argument.
    NO_SCOPE = Object.new.freeze
    private_constant :NO_SCOPE

    include PropsSetup
    include Filtering
    include Sorting

    extend ActiveModel::Naming
    include ActiveModel::Conversion

    extend Registry
    extend Registry::Export
    extend Description

    class << self
      include ContextDSL
      include ParamCoercion

      # Query wraps prop to recognize a `coerce:` hook - a per-prop callable
      # consulted by from_params before the built-in type switch, stripped here
      # so the shared PropsSetup never sees it. prop? routes through prop, so
      # both forms are covered by this single override. Every declaration
      # records its coercion (nil when absent) so a subclass that redeclares a
      # prop shadows the inherited hook instead of leaking it onto a retyped
      # prop. The hook is recorded only after the prop itself is accepted.
      def prop(name, type, kind = :keyword, coerce: nil, **options, &block)
        _validate_coercion!(name, coerce)
        if (name.is_a?(Symbol) || name.is_a?(String)) && name.to_sym == sort_param
          raise ArgumentError,
            "#{Dex.label(self)} prop :#{name} collides with `sort_param direction: :#{name}`. " \
            "Rename the prop or the direction param."
        end
        result = super(name, type, kind, **options, &block)
        _register_coercion(name, coerce)
        result
      end

      def scope(&block)
        raise ArgumentError, "scope requires a block." unless block

        @_scope_block = block
      end

      # Declares a companion direction param for from_params, folding e.g.
      # ?q[sort]=email&q[direction]=desc into the signed token "-email".
      def sort_param(direction: nil)
        unless direction.nil?
          unless direction.is_a?(Symbol) || direction.is_a?(String)
            raise ArgumentError, "sort_param direction: must be a Symbol or String, got #{direction.inspect}."
          end
          raise ArgumentError, "sort_param direction: must not be blank." if direction.to_s.strip.empty?

          if direction.to_sym == :sort || literal_properties.any? { |prop| prop.name == direction.to_sym }
            raise ArgumentError,
              "#{Dex.label(self)} sort_param direction: :#{direction} collides with " \
              "#{(direction.to_sym == :sort) ? "the sort param" : "prop :#{direction}"}. Choose another name."
          end

          @_sort_direction_param = direction.to_sym
        end
        return @_sort_direction_param if defined?(@_sort_direction_param)

        superclass.respond_to?(:sort_param) ? superclass.sort_param : nil
      end

      def _scope_block
        return @_scope_block if defined?(@_scope_block)

        superclass._scope_block if superclass.respond_to?(:_scope_block)
      end

      def new(scope: NO_SCOPE, sort: nil, **kwargs)
        scope = _injected_scope(scope)
        _inject_ambient_context(kwargs)
        sort_str = Dex::Deep.frozen_copy(sort&.to_s)
        sort_str = nil if sort_str&.empty?
        Sorting.validate!(self, sort_str) if sort_str

        instance = super(**kwargs)
        instance.send(:_init_query_state, scope, sort_str, Dex::Deep.frozen_copy(kwargs))
        instance
      end

      def call(scope: NO_SCOPE, sort: nil, **kwargs)
        new(scope: scope, sort: sort, **kwargs).resolve
      end

      def count(...)
        call(...).count
      end

      def exists?(...)
        call(...).exists?
      end

      def any?(...)
        call(...).any?
      end

      def param_key(key = nil)
        unless key.nil?
          named = (key.is_a?(Symbol) || key.is_a?(String)) && !key.to_s.strip.empty?
          unless named
            raise ArgumentError,
              "#{Dex.label(self)} param_key must not be blank: pass a non-blank Symbol or String, got #{key.inspect}."
          end

          @_param_key = Dex::Deep.frozen_copy(key.to_s)
          @_model_name = nil
        end
        return @_param_key if defined?(@_param_key)

        superclass.respond_to?(:param_key) ? superclass.param_key : nil
      end

      silence_redefinition_of_method :model_name
      def model_name
        return @_model_name if @_model_name

        pk = param_key
        model_name = if pk
          ActiveModel::Name.new(self, nil, pk.to_s.camelize).tap do |mn|
            mn.define_singleton_method(:param_key) { pk }
          end
        elsif name && !name.start_with?("#")
          super
        else
          ActiveModel::Name.new(self, nil, "Query")
        end
        @_model_name = _freeze_name_strings(model_name)
      end

      # ActiveModel::Name keeps its derived names as mutable Strings, and
      # several readers share one object (param_key is singular). The Name
      # is cached on the class, so freeze them to keep form and URL
      # helpers from changing it.
      def _freeze_name_strings(model_name)
        model_name.instance_variables.each do |ivar|
          value = model_name.instance_variable_get(ivar)
          value.freeze if value.is_a?(String)
        end
        model_name
      end
      private :_freeze_name_strings

      # Export

      def to_h
        Export.build_hash(self)
      end

      def to_json_schema
        Export.build_json_schema(self)
      end

      def from_params(params, scope: NO_SCOPE, **overrides)
        pk = model_name.param_key
        nested = _extract_nested_params(params, pk)

        sort_value = overrides.delete(:sort)&.to_s
        unless sort_value && !sort_value.empty?
          sort_value = nested.delete(:sort)&.to_s&.strip
          sort_value = nil if sort_value && sort_value.empty?
          sort_value = _fold_sort_direction(sort_value, nested)

          # User input: drop invalid sorts to fall back to the default
          sort_value = nil if sort_value && !Sorting.valid?(self, sort_value)
        end

        kwargs = {}

        literal_properties.each do |prop|
          pname = prop.name
          next if overrides.key?(pname)
          next if RefType.ref?(prop.type)

          raw = nested[pname]
          next if raw.nil?

          # Surrounding whitespace in a form field is never meaningful, so a
          # whitespace-only value counts as blank.
          raw = raw.strip if raw.is_a?(String)

          # A blank string is an explicit "cleared field" — it overrides the
          # prop default to nil. An absent param leaves the default intact,
          # and so does a malformed one: it is dropped as if absent.
          if raw.is_a?(String) && raw.empty? && _prop_optional?(pname)
            kwargs[pname] = nil
            next
          end

          value = _coerce_param(pname, prop.type, raw)
          kwargs[pname] = value unless ParamCoercion::INVALID.equal?(value)
        end

        kwargs.merge!(overrides)
        _require_external_props!(kwargs)
        kwargs[:sort] = sort_value if sort_value

        new(scope: scope, **kwargs)
      end

      # Strict sibling of from_params for serialized boundaries (agents,
      # APIs, MCP). Owns query props and sort only — no param_key nesting,
      # no direction folding, no blank-string leniency, and nothing is
      # silently dropped: unknown keys, duplicate String/Symbol keys,
      # unparseable values, and invalid sorts raise Dex::InvalidInput.
      # Ref-backed and context-mapped props are not external input and are
      # rejected as unknown keys.
      def from_serialized(hash, scope: NO_SCOPE)
        projection = _serialized_projection
        prepared = Dex::Input.prepare(self, hash, projection: projection + [:sort], values: :strict)

        # nil means the default sort; any other non-sort value is invalid.
        sort_value = prepared.delete(:sort)
        if !sort_value.nil? && !(sort_value.is_a?(String) && Sorting.valid?(self, sort_value))
          raise Dex::InvalidInput.new(
            "#{Dex.label(self)} received an invalid sort. " \
            "Valid sorts: #{_sort_registry.keys.map(&:inspect).join(", ")} " \
            "(prefix with \"-\" for descending).",
            path: "$.sort", expected: "sort name"
          )
        end

        # Convert before construction so InvalidInput reports the prop path
        # without including the value in a Literal constructor error.
        kwargs = prepared.to_h do |pname, raw|
          [pname, _coerce_serialized_param(pname, literal_properties[pname].type, raw)]
        end
        _require_external_props!(kwargs)

        kwargs[:sort] = sort_value if sort_value

        new(scope: scope, **kwargs)
      end

      # Validates an explicit scope: at entry and returns it normalized, or
      # nil when scope: was omitted. nil and false raise instead of meaning
      # "unscoped": a policy scope or `team&.users` that evaluates to nil
      # would otherwise return every row.
      def _injected_scope(scope)
        return nil if NO_SCOPE.equal?(scope)

        # Truthiness only. Calling == on a Mongoid association runs a query.
        unless scope
          raise ArgumentError,
            "#{Dex.label(self)} received scope: #{scope.inspect}. Omit scope: to query the base scope, " \
            "or pass a queryable scope (use `.none` to return no rows)."
        end

        normalized = Query::Backend.normalize_scope(scope)

        unless normalized.respond_to?(:klass)
          raise ArgumentError, "Injected scope must be a queryable scope (ActiveRecord relation or Mongoid criteria), got #{scope.class}."
        end

        normalized
      end

      # A required external prop (see _serialized_projection) that the
      # input does not supply is a typed input failure at its path, not
      # Literal's missing-keyword error. Context-mapped and ref props are
      # not external, so their absence is left to the constructor.
      def _require_external_props!(kwargs)
        _serialized_projection.each do |name|
          next if kwargs.key?(name)

          prop = literal_properties[name]
          next unless prop.required?

          expected = Dex::TypeSerializer.to_string(prop.type)
          raise Dex::InvalidInput.new(
            "#{Dex.label(self)} requires :#{name} (#{expected}), but the input does not supply a valid value.",
            path: "$.#{name}", expected: expected
          )
        end
      end

      # External input projection: declared props minus ref-backed props
      # (they hold model instances, not external data) and context-mapped
      # props (ambient identity values external input must not override).
      def _serialized_projection
        context_props = context_mappings.keys
        literal_properties
          .reject { |prop| context_props.include?(prop.name) || RefType.ref?(prop.type) }
          .map(&:name)
      end
    end

    def resolve
      base = Query::Backend.normalize_scope(_evaluate_scope)

      unless base.respond_to?(:klass)
        raise ArgumentError, "Scope block must return a queryable scope (ActiveRecord relation or Mongoid criteria), got #{base.class}."
      end

      relation = _apply_filters(base)
      relation = _apply_sort(Query::Backend.normalize_scope(relation))
      _merge_injected_scope(relation)
    end

    def sort
      _current_sort
    end

    # The current sort without its direction prefix, nil when unsorted.
    def sort_name
      sort_value = _current_sort
      sort_value && Query::Sorting.parse(sort_value).first
    end

    # :asc or :desc for the current sort, nil when unsorted.
    def sort_direction
      sort_value = _current_sort
      return unless sort_value

      Query::Sorting.parse(sort_value).last ? :desc : :asc
    end

    # A copy of this query with some props or the sort replaced. The
    # injected scope carries over and cannot be replaced: it often holds
    # authority, so a copy must not widen it.
    def with(**changes)
      klass = self.class
      if changes.key?(:scope)
        raise ArgumentError,
          "#{Dex.label(klass)}#with cannot replace the injected scope. Build a new query " \
          "with #{Dex.label(klass)}.new(scope: ...) instead."
      end

      names = klass.literal_properties.map(&:name)
      unknown = changes.keys - names - [:sort]
      unless unknown.empty?
        raise ArgumentError,
          "#{Dex.label(klass)}#with received unknown key(s) #{unknown.map(&:inspect).join(", ")}. " \
          "Valid keys: #{(names + [:sort]).map(&:inspect).join(", ")}."
      end

      # Rebuilt from the original input, so coercion blocks and defaults
      # apply once, as they did for this query.
      klass.new(scope: @_injected_scope || NO_SCOPE, sort: @_sort_value, **@_input, **changes)
    end

    def to_params
      result = {}

      self.class.literal_properties.each do |prop|
        # _Ref props hold model instances and from_params ignores them —
        # they don't belong in URL params.
        next if RefType.ref?(prop.type)

        value = PropsSetup.read(self, prop)
        result[prop.name] = value unless value.nil?
      end

      _write_sort_params(result)
      result
    end

    def persisted?
      false
    end

    private

    # Called by Query.new — scope: and sort: live outside the Literal-built
    # initializer because they are call options, not props. The scope
    # arrives validated and normalized, or nil when none was injected.
    def _init_query_state(injected_scope, sort_value, input)
      @_injected_scope = injected_scope
      @_sort_value = sort_value
      @_input = input
    end

    def _current_sort
      @_sort_value || self.class._sort_default
    end

    # With a declared direction param, the sort goes out the way
    # from_params reads it: a bare name plus "asc" or "desc".
    def _write_sort_params(result)
      return unless _current_sort

      direction_param = self.class.sort_param
      if direction_param
        result[:sort] = sort_name.name
        result[direction_param] = sort_direction.name
      else
        result[:sort] = _current_sort
      end
    end

    def _evaluate_scope
      block = self.class._scope_block
      raise ArgumentError, "No scope defined. Use `scope { Model.all }` in your Query class." unless block

      instance_exec(&block)
    end

    # The injected scope is intersected with the final relation, after
    # filters and sort: a block that returns a replacement relation or
    # widens it with `or` still cannot return rows outside the injected
    # scope. Intersection (not AR merge) also keeps a conflicting base
    # predicate. See Backend.intersect_scopes.
    def _merge_injected_scope(relation)
      return relation unless @_injected_scope

      relation = Query::Backend.normalize_scope(relation)

      unless relation.respond_to?(:klass)
        raise ArgumentError,
          "#{Dex.label(self.class)} cannot apply the injected scope: a filter or sort block returned " \
          "#{relation.class}. With scope: injected, filter and sort blocks must return a queryable scope " \
          "(ActiveRecord relation or Mongoid criteria)."
      end

      Query::Backend.intersect_scopes(relation, @_injected_scope)
    end
  end
end
