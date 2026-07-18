# frozen_string_literal: true

module Dex
  module Authorize
    # Operation-aware ref resolution. Replaces the context-free
    # `Model.find` coercion block on Operation ref props, handling direct,
    # nilable, and array-wrapped refs uniformly, and — for
    # `_Ref(Model, scope: :authorized)` — resolving through the bridge's
    # scope intersected with the model's base relation, so unauthorized
    # and nonexistent IDs are the identical public not-found.
    #
    # Resolution records stable metadata on the instance (the serialized
    # source IDs, keyed by prop) that call-time replacement uses: the evaluator
    # re-resolves scoped refs by those IDs under the *current* principal
    # and replaces the prop values, so a record loaded (and possibly
    # mutated) under actor A is never the object perform sees under
    # actor B. A ScopeRequest is rebuilt from the current principal at
    # every use — never captured.
    module RefResolver
      METADATA_IVAR = :@_dex_scoped_ref_sources

      module_function

      # Entry point for the prop coercion block (instance_exec'd, so
      # `instance` is the operation being constructed).
      def coerce(instance, prop_name, type, value)
        shape = shape_of(type)
        resolved = resolve_shaped(instance.class, prop_name, shape, value)
        record_sources(instance, prop_name, shape, resolved) if shape[:ref].scope
        resolved
      end

      # Call-time replacement: re-resolve every scoped-ref prop by its
      # recorded source IDs under the current principal and replace the
      # prop value with the freshly loaded record(s).
      def rescope!(instance)
        klass = instance.class
        scoped_ref_props(klass).each do |prop|
          shape = shape_of(prop.type)
          sources = sources_for(instance, prop, shape)
          fresh = resolve_shaped(klass, prop.name, shape, sources)
          instance.instance_variable_set(:"@#{prop.name}", fresh)
          record_sources(instance, prop.name, shape, fresh)
        end
        nil
      end

      def scoped_ref_props(klass)
        return [] unless klass.respond_to?(:literal_properties)

        klass.literal_properties.select do |prop|
          Dex::RefType.ref?(prop.type) && unwrap_ref(prop.type).scope
        end
      end

      def scoped_locked_props?(klass)
        scoped_ref_props(klass).any? { |prop| unwrap_ref(prop.type).lock }
      end

      # Under-lock reacquisition (Layer::Transaction): a fresh scope
      # request, the intersected relation with the row lock applied, found
      # by the recorded source IDs. Replaces the prop value — never merely
      # verifies. A miss (revocation between evaluation and lock) raises
      # ScopedRefNotFound, rolling the transaction back.
      def relock!(instance, prop, array: false)
        klass = instance.class
        shape = shape_of(prop.type)
        sources = sources_for(instance, prop, shape)
        return if sources.nil?

        relation = scoped_relation(klass, prop.name, shape[:ref]).lock
        finder = lambda do |id|
          relation.find(id)
        rescue Dex::NotAuthorized, EvaluationError
          raise
        rescue => e
          raise e unless not_found_error?(e)

          raise ScopedRefNotFound.new(
            operation: Authorize.source_label(klass), prop: prop.name, model: shape[:ref].model_class
          )
        end

        fresh = if array
          sources.map { |id| id.nil? ? nil : finder.call(id) }
        else
          finder.call(sources)
        end

        instance.instance_variable_set(:"@#{prop.name}", fresh)
        record_sources(instance, prop.name, shape, fresh)
        nil
      end

      # --- shape handling: direct | nilable | array | nilable(array) ---

      def shape_of(type)
        if type.is_a?(Dex::RefType)
          { kind: :direct, ref: type }
        elsif type.is_a?(Literal::Types::NilableType)
          inner = shape_of(type.type)
          inner.merge(nilable: true)
        elsif type.is_a?(Literal::Types::ArrayType) && Dex::RefType.ref?(type.type)
          { kind: :array, ref: unwrap_ref(type.type) }
        else
          raise ArgumentError, "unsupported ref type shape: #{type.inspect}"
        end
      end

      def unwrap_ref(type)
        return type if type.is_a?(Dex::RefType)

        unwrap_ref(type.type)
      end

      def resolve_shaped(klass, prop_name, shape, value)
        return nil if value.nil?

        case shape[:kind]
        when :direct
          resolve_one(klass, prop_name, shape[:ref], value)
        when :array
          unless value.is_a?(Array)
            raise ArgumentError,
              "#{Authorize.source_label(klass)} prop :#{prop_name} expects an Array of " \
              "#{shape[:ref].model_class} records or IDs, got #{value.class}."
          end
          value.map { |element| resolve_one(klass, prop_name, shape[:ref], element) }
        end
      end

      def resolve_one(klass, prop_name, ref, value)
        return nil if value.nil?
        return validate_instance!(klass, prop_name, ref, value) if value.is_a?(ref.model_class)

        unless value.is_a?(String) || value.is_a?(Symbol) || value.is_a?(Integer)
          # Not an ID we can resolve — hand back as-is so Literal's type
          # check reports the mismatch through its normal path.
          return value
        end

        if ref.scope
          find_scoped(klass, prop_name, ref, value)
        else
          ref.model_class.find(value)
        end
      end

      # Scoped refs re-resolve by ID; an unsaved instance or a nil id has
      # no stable identity to re-resolve, so it can never satisfy a scoped
      # ref.
      def validate_instance!(klass, prop_name, ref, record)
        return record unless ref.scope

        id = record.respond_to?(:id) ? record.id : nil
        if id.nil? || (record.respond_to?(:new_record?) && record.new_record?)
          raise ArgumentError,
            "#{Authorize.source_label(klass)} prop :#{prop_name} is a scoped ref — it re-resolves " \
            "records by ID through the principal's scope, so it requires a persisted " \
            "#{ref.model_class} (or an ID). Got an unsaved or id-less instance."
        end

        record
      end

      def find_scoped(klass, prop_name, ref, id)
        relation = scoped_relation(klass, prop_name, ref)
        relation.find(id)
      rescue Dex::NotAuthorized, EvaluationError
        raise
      rescue => e
        raise e unless not_found_error?(e)

        raise ScopedRefNotFound.new(
          operation: Authorize.source_label(klass),
          prop: prop_name,
          model: ref.model_class
        )
      end

      def scoped_relation(klass, prop_name, ref)
        bridge = Authorize.bridge_for(klass)
        unless bridge
          raise EvaluationError,
            "#{Authorize.source_label(klass)} prop :#{prop_name} uses scope: :authorized but no " \
            "bridge is configured. Set config.authorize_with or declare authorize_with on the class."
        end
        Authorize.validate_bridge!(bridge, "authorize bridge")
        unless bridge.respond_to?(:scope)
          raise EvaluationError,
            "#{bridge.class} does not implement scope(request), required by scope: :authorized " \
            "on #{Authorize.source_label(klass)} prop :#{prop_name}."
        end

        Authorize.validate_capabilities!(bridge,
          policy: ref.policy, namespace: ref.namespace,
          scope_type: ref.scope_type, scope_name: ref.scope_name)

        request = build_request(klass, prop_name, ref, bridge)
        scoped = ask_scope(bridge, request)
        validated = validate_scope_result!(bridge, ref, scoped)
        Dex::Query::Backend.intersect_scopes(ref.model_class.all, validated)
      end

      # Rebuilt fresh at every use — authority is always evaluated fresh.
      def build_request(klass, prop_name, ref, bridge)
        ScopeRequest.new(
          principal: Dex.principal,
          source: klass,
          operation: klass,
          purpose: :ref,
          prop: prop_name,
          action: ref.action || Authorize.derived_action(klass),
          subject: ref.model_class,
          scope_type: ref.scope_type,
          scope_name: ref.scope_name,
          policy: ref.policy,
          namespace: ref.namespace,
          policy_context: Authorize.context_snapshot(bridge),
          annotations: klass.respond_to?(:annotations) ? klass.annotations : {}
        )
      end

      def ask_scope(bridge, request)
        bridge.scope(request)
      rescue EvaluationError
        raise
      rescue => e
        raise EvaluationError, "#{bridge.class}#scope raised #{e.class}: #{e.message}"
      end

      def validate_scope_result!(bridge, ref, scoped)
        normalized = Dex::Query::Backend.normalize_scope(scoped)
        unless normalized.respond_to?(:klass)
          raise EvaluationError,
            "#{bridge.class}#scope must return a queryable scope (ActiveRecord relation or " \
            "Mongoid criteria), got #{scoped.class}."
        end
        unless normalized.klass == ref.model_class
          raise EvaluationError,
            "#{bridge.class}#scope returned a #{normalized.klass} scope for a " \
            "#{ref.model_class} ref."
        end

        normalized
      end

      def not_found_error?(exception)
        (defined?(ActiveRecord::RecordNotFound) && exception.is_a?(ActiveRecord::RecordNotFound)) ||
          (defined?(Mongoid::Errors::DocumentNotFound) && exception.is_a?(Mongoid::Errors::DocumentNotFound))
      end

      # --- stable resolution metadata ---

      # The recorded source IDs for a prop; when construction bypassed the
      # coercion path (trusted internal wiring), fall back to the current
      # records' ids — re-resolution through the current principal's scope
      # still applies.
      def sources_for(instance, prop, shape)
        sources_map = recorded_sources(instance)
        return sources_map[prop.name] if sources_map.key?(prop.name)

        current = instance.instance_variable_defined?(:"@#{prop.name}") ?
          instance.instance_variable_get(:"@#{prop.name}") : nil
        return nil if current.nil?

        if shape[:kind] == :array
          current.map { |record| record && serialize_id(record.id) }
        else
          serialize_id(current.id)
        end
      end

      def record_sources(instance, prop_name, shape, resolved)
        sources = if resolved.nil?
          nil
        elsif shape[:kind] == :array
          resolved.map { |record| record && serialize_id(record.id) }
        else
          serialize_id(resolved.id)
        end

        recorded_sources(instance)[prop_name] = sources
      end

      def recorded_sources(instance)
        unless instance.instance_variable_defined?(METADATA_IVAR)
          instance.instance_variable_set(METADATA_IVAR, {})
        end
        instance.instance_variable_get(METADATA_IVAR)
      end

      def serialize_id(id)
        id.respond_to?(:as_json) ? id.as_json : id
      end
    end
  end
end
