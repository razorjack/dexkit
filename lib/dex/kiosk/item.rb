# frozen_string_literal: true

module Dex
  class Kiosk
    # One exposed item: a full, explicit projection of inputs, outputs,
    # visibility, and errors. Validated completely at declaration — a
    # kiosk that boots is a kiosk whose projections hold.
    Item = Data.define(:kind, :name, :source, :visible, :params, :serialize, :errors,
      :returns, :annotations, :unscoped_refs, :only_sorts, :limit, :max_offset,
      :total, :scope, :subject, :action, :scope_name, :scope_type, :policy, :namespace) do
      def operation? = kind == :operation
      def query? = kind == :query
      def explain? = kind == :explain
    end

    # Builds and validates Items. All failures are declaration-time
    # ArgumentErrors with prescriptive messages.
    module ItemBuilder
      RESERVED_CODES = %i[unknown_item invalid_params not_authorized dispatch_failed].freeze
      DEFAULT_QUERY_LIMIT = 25

      module_function

      def operation_item(kiosk, source, as: nil, visible: nil, params: nil, serialize: nil,
        errors: nil, returns: nil, annotations: nil, unscoped_refs: nil)
        validate_source!(kiosk, source, Dex::Operation, "operation")
        name = external_name(kiosk, source, as)
        validate_stance!(kiosk, source)
        visible = validate_visibility!(kiosk, name, source, visible, kind: :operation)
        projection = operation_projection!(kiosk, name, source, params, unscoped_refs)
        serialize = validate_serialize!(kiosk, name, serialize)
        error_projection = validate_errors!(kiosk, name, source, errors)
        returns = validate_returns!(kiosk, name, returns)
        annotations = validate_annotations!(kiosk, name, annotations)

        Item.new(
          kind: :operation, name: name, source: source, visible: visible,
          params: projection, serialize: serialize, errors: error_projection,
          returns: returns, annotations: annotations, unscoped_refs: unscoped_refs,
          only_sorts: nil, limit: nil, max_offset: nil, total: nil, scope: nil,
          subject: nil, action: nil, scope_name: nil, scope_type: nil, policy: nil,
          namespace: nil
        ).freeze
      end

      def query_item(kiosk, source, as: nil, visible: nil, params: nil, serialize: nil,
        scope: nil, subject: nil, to: nil, only_sorts: nil, limit: DEFAULT_QUERY_LIMIT,
        max_offset: Dex::Input::DEFAULT_MAX_OFFSET, total: true, returns: nil,
        annotations: nil, scope_name: nil, scope_type: nil, with: nil, namespace: nil)
        validate_source!(kiosk, source, Dex::Query, "query")
        name = external_name(kiosk, source, as)
        validate_base_scope!(kiosk, name, source)
        visible = validate_visibility!(kiosk, name, source, visible, kind: :query)
        projection = query_projection!(kiosk, name, source, params)
        serialize = validate_serialize!(kiosk, name, serialize)
        scope = validate_query_scope!(kiosk, name, scope, subject)
        only_sorts = validate_only_sorts!(kiosk, name, source, only_sorts)
        validate_pagination!(kiosk, name, limit, max_offset)
        returns = validate_returns!(kiosk, name, returns)
        annotations = validate_annotations!(kiosk, name, annotations)

        Item.new(
          kind: :query, name: name, source: source, visible: visible,
          params: projection, serialize: serialize, errors: {}, returns: returns,
          annotations: annotations, unscoped_refs: nil, only_sorts: only_sorts,
          limit: limit, max_offset: max_offset, total: total, scope: scope,
          subject: subject, action: to.nil? ? :index : Dex::Authorize.normalize_action(to, "query item"),
          scope_name: scope_name, scope_type: scope_type, policy: with, namespace: namespace
        ).freeze
      end

      def explain_item(kiosk)
        Item.new(
          kind: :explain, name: "explain", source: kiosk, visible: true,
          params: %i[name params], serialize: :value, errors: {}, returns: nil,
          annotations: {}, unscoped_refs: nil, only_sorts: nil, limit: nil,
          max_offset: nil, total: nil, scope: nil, subject: nil, action: nil,
          scope_name: nil, scope_type: nil, policy: nil, namespace: nil
        ).freeze
      end

      # --- shared validation ---

      def validate_source!(kiosk, source, base, label)
        return if source.is_a?(Class) && source < base

        raise ArgumentError,
          "#{kiosk_label(kiosk)} #{label} expects a #{base} subclass, got #{source.inspect}."
      end

      def external_name(kiosk, source, as)
        if as.nil?
          if kiosk.name
            raise ArgumentError,
              "#{kiosk_label(kiosk)} items require as: — the stable external name is part " \
              "of the projection (e.g. as: \"cancel_order\")."
          end

          return derive_name(source)
        end

        unless as.is_a?(String) && !as.strip.empty?
          raise ArgumentError,
            "#{kiosk_label(kiosk)} as: must be a non-blank String, got #{as.inspect}."
        end

        as
      end

      def derive_name(source)
        base = source.name
        raise ArgumentError, "Cannot derive an external name for an anonymous class; pass as:." unless base

        base.underscore.tr("/", "_")
      end

      def validate_stance!(kiosk, source)
        return unless source.authorization == :undeclared

        raise ArgumentError,
          "#{kiosk_label(kiosk)} cannot expose #{source.name || source} — it has no " \
          "authorization stance. Declare authorize checks (:protected) or authorize false " \
          "(:open) on the operation."
      end

      def validate_visibility!(kiosk, name, source, visible, kind:)
        case visible
        when true
          true
        when Proc
          visible
        when :authorized
          if kind == :query
            raise ArgumentError,
              "#{kiosk_label(kiosk)} item #{name.inspect}: visible: :authorized applies to " \
              "operations only — queries have no targetless authorize declaration. Use " \
              "visible: { subject:, to: } or a lambda."
          end
          targetless = source._authorize_declarations.any? { |d| d.kind == :class }
          unless targetless
            raise ArgumentError,
              "#{kiosk_label(kiosk)} item #{name.inspect}: visible: :authorized requires a " \
              "targetless authorize declaration on #{source.name || source} (authorize or " \
              "authorize subject: X, to: :y) — record-level declarations cannot be evaluated " \
              "before params exist."
          end
          :authorized
        when Hash
          subject = visible[:subject]
          action = visible[:to]
          unless (visible.keys - %i[subject to]).empty? && subject && action
            raise ArgumentError,
              "#{kiosk_label(kiosk)} item #{name.inspect}: visible: with a Hash takes exactly " \
              "subject: and to:, got #{visible.inspect}."
          end
          { subject: subject, to: Dex::Authorize.normalize_action(action, "visible:") }
        else
          raise ArgumentError,
            "#{kiosk_label(kiosk)} item #{name.inspect} requires visible: — true, a lambda, " \
            ":authorized, or { subject:, to: }. Visibility is part of the projection; there is " \
            "no default."
        end
      end

      def operation_projection!(kiosk, name, source, params, unscoped_refs)
        context_props = source.context_mappings.keys
        all_props = source.literal_properties.map(&:name)

        projection = case params
        when :all
          all_props - context_props
        when Array
          params
        else
          raise ArgumentError,
            "#{kiosk_label(kiosk)} item #{name.inspect} requires params: — an allowlist of " \
            "prop names or :all. The input projection is explicit; there is no default."
        end

        projection.each do |prop|
          unless all_props.include?(prop)
            raise ArgumentError,
              "#{kiosk_label(kiosk)} item #{name.inspect} projects undeclared prop " \
              ":#{prop}. Declared props: #{all_props.map(&:inspect).join(", ")}."
          end
          if context_props.include?(prop)
            raise ArgumentError,
              "#{kiosk_label(kiosk)} item #{name.inspect} projects context-mapped prop " \
              ":#{prop}. Context props carry ambient identity values — external input can " \
              "never supply them."
          end
        end

        missing = required_props(source, context_props) - projection
        unless missing.empty?
          raise ArgumentError,
            "#{kiosk_label(kiosk)} item #{name.inspect} params: omits required prop(s) " \
            "#{missing.map(&:inspect).join(", ")} — the item could never execute. Project them " \
            "or make them optional."
        end

        validate_projected_refs!(kiosk, name, source, projection, unscoped_refs)
        projection.freeze
      end

      def required_props(source, context_props)
        source.literal_properties.select do |prop|
          next false if context_props.include?(prop.name)
          next false if prop.default?

          !prop.type.is_a?(Literal::Types::NilableType)
        end.map(&:name)
      end

      def validate_projected_refs!(kiosk, name, source, projection, unscoped_refs)
        return if unscoped_refs == :allow

        source.literal_properties.each do |prop|
          next unless projection.include?(prop.name)
          next unless Dex::RefType.ref?(prop.type)

          ref = Dex::Authorize::RefResolver.unwrap_ref(prop.type)
          next if ref.scope

          raise ArgumentError,
            "#{kiosk_label(kiosk)} item #{name.inspect} projects unscoped ref prop " \
            ":#{prop.name} — external IDs would resolve through a global #{ref.model_class}.find. " \
            "Use _Ref(#{ref.model_class}, scope: :authorized) or opt out loudly with " \
            "unscoped_refs: :allow."
        end
      end

      def query_projection!(kiosk, name, source, params)
        allowed = source._serialized_projection

        projection = case params
        when :all
          allowed
        when Array
          params
        else
          raise ArgumentError,
            "#{kiosk_label(kiosk)} item #{name.inspect} requires params: — the complete " \
            "external input projection (an Array of query prop names, or :all)."
        end

        projection.each do |prop|
          next if allowed.include?(prop)

          raise ArgumentError,
            "#{kiosk_label(kiosk)} item #{name.inspect} projects #{prop.inspect}, which is " \
            "not an exposable query prop (ref-backed and context-mapped props are never " \
            "external input). Exposable: #{allowed.map(&:inspect).join(", ")}."
        end

        projection.freeze
      end

      # The item's scope: is *injected* into the query — Query#resolve
      # still requires the class-level scope block first. Without it,
      # every dispatch would fail; catch that at declaration.
      def validate_base_scope!(kiosk, name, source)
        return if source._scope_block

        raise ArgumentError,
          "#{kiosk_label(kiosk)} item #{name.inspect}: #{source.name || source} has no " \
          "scope block, so it can never resolve. Declare `scope { Model.all }` on the query " \
          "class — the item's scope: narrows it, it does not replace it."
      end

      def validate_query_scope!(kiosk, name, scope, subject)
        case scope
        when :authorized
          unless subject.is_a?(Class)
            raise ArgumentError,
              "#{kiosk_label(kiosk)} item #{name.inspect}: scope: :authorized requires an " \
              "explicit subject: model class for the bridge's scope request."
          end
          :authorized
        when Proc
          scope
        else
          raise ArgumentError,
            "#{kiosk_label(kiosk)} item #{name.inspect} requires scope: — :authorized " \
            "(with subject:) or a lambda returning a relation. Queries never run unscoped."
        end
      end

      def validate_only_sorts!(kiosk, name, source, only_sorts)
        return nil if only_sorts.nil?

        declared = source._sort_registry.keys
        only_sorts.each do |sort|
          next if declared.include?(sort)

          raise ArgumentError,
            "#{kiosk_label(kiosk)} item #{name.inspect} only_sorts: includes unknown sort " \
            "#{sort.inspect}. Declared sorts: #{declared.map(&:inspect).join(", ")}."
        end
        only_sorts.map(&:to_sym).freeze
      end

      def validate_pagination!(kiosk, name, limit, max_offset)
        unless limit.is_a?(Integer) && limit >= 1
          raise ArgumentError,
            "#{kiosk_label(kiosk)} item #{name.inspect} limit: must be a positive Integer, " \
            "got #{limit.inspect}."
        end
        return if max_offset.is_a?(Integer) && max_offset >= 0

        raise ArgumentError,
          "#{kiosk_label(kiosk)} item #{name.inspect} max_offset: must be a non-negative " \
          "Integer, got #{max_offset.inspect}."
      end

      def validate_serialize!(kiosk, name, serialize)
        return serialize if serialize == :value || serialize.respond_to?(:call)

        raise ArgumentError,
          "#{kiosk_label(kiosk)} item #{name.inspect} requires serialize: — a lambda " \
          "projecting the result, or :value to pass it through. Output projection is explicit; " \
          "there is no default."
      end

      def validate_errors!(kiosk, name, source, errors)
        catalog = source.contract.error_definitions

        case errors
        when :all
          expand_all_errors(kiosk, name, catalog)
        when Hash
          errors.each_with_object({}) do |(code, projection), result|
            validate_error_code!(kiosk, name, code, catalog)
            result[code] = normalize_error_projection(kiosk, name, code, projection)
          end.freeze
        else
          raise ArgumentError,
            "#{kiosk_label(kiosk)} item #{name.inspect} requires errors: — the public error " \
            "projection ({ code => message } or :all). Runtime error! messages are never " \
            "exposed by default."
        end
      end

      def expand_all_errors(kiosk, name, catalog)
        catalog.each_with_object({}) do |definition, result|
          code = definition[:code]
          validate_reserved_code!(kiosk, name, code)
          if definition[:message].nil? || definition[:ambiguous]
            raise ArgumentError,
              "#{kiosk_label(kiosk)} item #{name.inspect} declares errors: :all, but code " \
              "#{code.inspect} has #{definition[:ambiguous] ? "conflicting static messages" : "no static message"}. " \
              "errors: :all requires one unambiguous static message per code — declare it with " \
              "`error #{code.inspect}, \"...\"` or project the code explicitly."
          end
          result[code] = { message: definition[:message] }
        end.freeze
      end

      def validate_error_code!(kiosk, name, code, catalog)
        validate_reserved_code!(kiosk, name, code)
        return if catalog.any? { |definition| definition[:code] == code }

        raise ArgumentError,
          "#{kiosk_label(kiosk)} item #{name.inspect} projects unknown error code " \
          "#{code.inspect}. The operation's catalog: #{catalog.map { |d| d[:code].inspect }.join(", ")}."
      end

      def validate_reserved_code!(kiosk, name, code)
        return unless RESERVED_CODES.include?(code)

        raise ArgumentError,
          "#{kiosk_label(kiosk)} item #{name.inspect} projects #{code.inspect}, a reserved " \
          "protocol code (#{RESERVED_CODES.map(&:inspect).join(", ")}). Rename the business error."
      end

      def normalize_error_projection(kiosk, name, code, projection)
        case projection
        when String
          { message: projection }
        when Hash
          message = projection[:message]
          details = projection[:details]
          valid = (projection.keys - %i[message details]).empty? && message.is_a?(String) &&
            (details.nil? || details.respond_to?(:call))
          unless valid
            raise ArgumentError,
              "#{kiosk_label(kiosk)} item #{name.inspect} error #{code.inspect} projection " \
              "takes message: (String) and optional details: (lambda), got #{projection.inspect}."
          end
          { message: message, details: details }.compact
        else
          raise ArgumentError,
            "#{kiosk_label(kiosk)} item #{name.inspect} error #{code.inspect} must project " \
            "a String message or { message:, details: }, got #{projection.inspect}."
        end
      end

      def validate_returns!(kiosk, name, returns)
        return nil if returns.nil?
        return returns if returns.respond_to?(:===)

        raise ArgumentError,
          "#{kiosk_label(kiosk)} item #{name.inspect} returns: must be a Dex/Literal type " \
          "(anything implementing ===), got #{returns.inspect}."
      end

      def validate_annotations!(kiosk, name, annotations)
        return {}.freeze if annotations.nil?

        normalized = begin
          Dex::Wire::Strict.call(annotations)
        rescue Dex::Wire::UnsafeValue => e
          raise ArgumentError,
            "#{kiosk_label(kiosk)} item #{name.inspect} annotations: must be JSON-safe: #{e.message}"
        end
        symbolized = normalized.to_h { |key, value| [key.to_sym, value] }
        Dex::Authorize.deep_freeze(symbolized)
      end

      def kiosk_label(kiosk)
        kiosk.name || "Dex::Kiosk"
      end
    end
  end
end
