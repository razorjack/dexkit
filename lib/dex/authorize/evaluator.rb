# frozen_string_literal: true

module Dex
  module Authorize
    # Executor-owned authorization evaluator. Deliberately NOT a pipeline layer: the pipeline
    # is user-composable (at: :outer legally wraps everything), so nothing
    # composed into it can be a security boundary. Executable#call!
    # invokes it before pipeline.execute — no entry to remove,
    # reorder, shadow, or wrap.
    module Evaluator
      module_function

      # Evaluates a :protected class's declarations against the current
      # identity. Scoped-ref props are re-resolved and replaced first, so
      # record checks and perform always see records freshly loaded under
      # the current principal. Raises NotAuthorized on denial,
      # EvaluationError on misconfiguration. A nil principal is not a pass
      # — the bridge or block sees nil and decides.
      def call!(instance, phase: :execute, execution_id: nil)
        klass = instance.class
        validate_scoped_locks!(klass)
        RefResolver.rescope!(instance)
        return unless klass.authorization == :protected

        evaluate!(instance, phase: phase, execution_id: execution_id)
        nil
      end

      # scope: :authorized + lock: true promises under-lock reacquisition
      # inside Layer::Transaction. That promise requires the canonical
      # Transaction layer (class identity — a same-name replacement does
      # not count) with transactions actually enabled. A security property
      # never silently disappears.
      def validate_scoped_locks!(klass)
        return unless RefResolver.scoped_locked_props?(klass)

        entry = klass.pipeline.layers.find { |candidate| candidate.name == :transaction }
        unless entry && entry.layer.equal?(Dex::Layer::Transaction)
          raise ArgumentError,
            "#{Dex.label(klass)} declares _Ref(scope: :authorized, lock: true) props, " \
            "which are reacquired under lock inside the canonical Dex::Layer::Transaction — but the " \
            "pipeline has #{entry ? "a replacement :transaction layer (#{entry.layer})" : "no :transaction layer"}. " \
            "Restore Layer::Transaction or drop lock: true."
        end

        return if Dex::Layer::Transaction.enabled?(klass)

        adapter = Dex::Layer::Transaction.adapter_for(klass)

        raise ArgumentError,
          "#{Dex.label(klass)} declares _Ref(scope: :authorized, lock: true) props, " \
          "but transactions are #{adapter ? "disabled (transaction false)" : "unavailable (no adapter)"}. " \
          "Under-lock reacquisition needs an open transaction — enable it or drop lock: true."
      end

      # Record checks re-run under the row lock (Layer::Transaction, after
      # scoped locked refs were reacquired and replaced).
      def recheck_records!(instance, props:, phase: :execute, execution_id: nil)
        klass = instance.class
        return unless klass.authorization == :protected

        declarations = klass._authorize_declarations.select do |declaration|
          declaration.kind == :record && props.include?(declaration.prop)
        end
        return if declarations.empty?

        bridge = bridge_if_needed(klass, declarations)
        policy_context = Authorize.context_snapshot(bridge || NULL_BRIDGE)
        declarations.each do |declaration|
          evaluate_declaration!(instance, declaration, bridge, policy_context,
            phase: phase, execution_id: execution_id)
        end
        nil
      end

      def evaluate!(instance, phase: :execute, execution_id: nil)
        klass = instance.class
        declarations = klass._authorize_declarations
        bridge = bridge_if_needed(klass, declarations)
        policy_context = Authorize.context_snapshot(bridge || NULL_BRIDGE)

        declarations.each do |declaration|
          evaluate_declaration!(instance, declaration, bridge, policy_context,
            phase: phase, execution_id: execution_id)
        end
        nil
      end

      # The targetless (class-level) declarations, evaluated without an
      # instance. Kiosk `visible: :authorized` asks this before params
      # exist. The bridge, capability, and exact-boolean rules are the ones
      # execution applies, so a misconfiguration raises EvaluationError
      # here too.
      def targetless_allowed?(klass)
        declarations = klass._authorize_declarations.select { |declaration| declaration.kind == :class }
        bridge = bridge_if_needed(klass, declarations)
        policy_context = Authorize.context_snapshot(bridge || NULL_BRIDGE)

        declarations.all? do |declaration|
          subject = (declaration.subject == :self) ? klass : declaration.subject
          action = declaration.action || Authorize.derived_action(klass)
          check = build_check(klass, declaration, bridge, policy_context,
            kind: :class, action: action, target: nil, subject: subject)
          ask_bridge(bridge, check)
        end
      end

      # Builds the instance that preflight evaluates. Scoped refs are
      # re-resolved under the current principal, as call! does, so
      # preflight checks the record execution would load and not an
      # instance the caller passed in. Raises ScopedRefNotFound when a
      # scoped ref does not resolve.
      def preflight_instance(klass, **kwargs)
        instance = klass.new(**kwargs)
        RefResolver.rescope!(instance)
        instance
      end

      # The preflight answer for an instance built by preflight_instance.
      def allowed?(instance)
        return true unless instance.class.authorization == :protected

        check_results(instance).all? { |result| result[:allowed] }
      end

      # Per-declaration boolean evaluation for preflight/explain — same
      # semantics as evaluate!, but collects results instead of raising
      # NotAuthorized. EvaluationError still propagates.
      def check_results(instance)
        klass = instance.class
        declarations = klass._authorize_declarations
        bridge = bridge_if_needed(klass, declarations)
        policy_context = Authorize.context_snapshot(bridge || NULL_BRIDGE)

        declarations.map do |declaration|
          allowed = begin
            evaluate_declaration!(instance, declaration, bridge, policy_context,
              phase: :preflight, execution_id: nil, instrument: false)
            true
          rescue Dex::NotAuthorized
            false
          end
          { declaration: declaration, allowed: allowed }
        end
      end

      def evaluate_declaration!(instance, declaration, bridge, policy_context,
        phase:, execution_id:, instrument: true)
        klass = instance.class
        action = declaration.action ||
          ((declaration.kind == :block) ? nil : Authorize.derived_action(klass))

        allowed, target = case declaration.kind
        when :block
          [evaluate_block(instance, declaration), nil]
        when :class
          subject = (declaration.subject == :self) ? klass : declaration.subject
          check = build_check(klass, declaration, bridge, policy_context,
            kind: :class, action: action, target: nil, subject: subject)
          [ask_bridge(bridge, check), subject]
        when :record
          record = PropsSetup.read(instance, declaration.prop)
          if record.nil?
            [true, nil]
          else
            check = build_check(klass, declaration, bridge, policy_context,
              kind: :record, action: action, target: record, subject: record.class)
            [ask_bridge(bridge, check), record]
          end
        end

        return if allowed

        deny!(klass, action, target,
          phase: phase, execution_id: execution_id, instrument: instrument)
      end

      # --- helpers ---

      NULL_BRIDGE = Object.new.freeze

      def bridge_if_needed(klass, declarations)
        return nil unless declarations.any? { |d| d.kind != :block }

        bridge = Authorize.bridge_for(klass)
        unless bridge
          raise EvaluationError,
            "#{Dex.label(klass)} declares authorize checks but no bridge is configured. " \
            "Set config.authorize_with (e.g. Dex::Authorize::Pundit.new) or declare authorize_with " \
            "on the class."
        end

        Authorize.validate_bridge!(bridge, "authorize bridge")
      end

      def build_check(klass, declaration, bridge, policy_context, kind:, action:, target:, subject:)
        Authorize.validate_capabilities!(bridge,
          policy: declaration.policy, namespace: declaration.namespace)

        Check.new(
          principal: Dex.principal,
          operation: klass,
          kind: kind,
          action: action,
          target: target,
          subject: subject,
          policy: declaration.policy,
          namespace: declaration.namespace,
          policy_context: policy_context,
          prop: declaration.prop,
          annotations: klass.annotations
        )
      end

      def ask_bridge(bridge, check)
        result = begin
          bridge.allowed?(check)
        rescue Dex::NotAuthorized, EvaluationError
          raise
        rescue => e
          raise EvaluationError,
            "#{bridge.class}#allowed? raised #{e.class}: #{e.message}"
        end

        unless result == true || result == false
          raise EvaluationError,
            "#{bridge.class}#allowed? must return exactly true or false, got #{result.inspect}."
        end

        result
      end

      def evaluate_block(instance, declaration)
        result = catch(:_dex_halt) do
          instance.instance_exec(&declaration.block)
        rescue => e
          raise EvaluationError,
            "authorize block#{" :#{declaration.name}" if declaration.name} on " \
            "#{Dex.label(instance.class)} raised #{e.class}: #{e.message}"
        end

        if result.is_a?(Dex::Halt)
          raise EvaluationError,
            "authorize block#{" :#{declaration.name}" if declaration.name} on " \
            "#{Dex.label(instance.class)} called error!/success!. " \
            "Authorization blocks must return exactly true or false."
        end
        unless result == true || result == false
          raise EvaluationError,
            "authorize block#{" :#{declaration.name}" if declaration.name} on " \
            "#{Dex.label(instance.class)} must return exactly true or false, " \
            "got #{result.inspect}."
        end

        result
      end

      def deny!(klass, action, target, phase:, execution_id:, instrument: true)
        identity = Authorize.reduced_identity
        target_descriptor = Authorize.target_descriptor(target)

        if instrument
          Dex::Instrumentation.notify(:operation_denied,
            class: klass.name || klass.to_s,
            phase: phase,
            execution_id: execution_id,
            trace_id: Dex::Trace.trace_id,
            action: action,
            actor: identity)
        end

        raise Dex::NotAuthorized.new(
          operation: klass.name || klass.to_s,
          action: action,
          actor_descriptor: identity,
          target_descriptor: target_descriptor
        )
      end
    end
  end
end
