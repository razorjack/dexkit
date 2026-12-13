# frozen_string_literal: true

module Dex
  class Kiosk
    # The dispatch engine behind Kiosk.call. One return contract: every
    # path produces Dex::Ok or Dex::Err — unknown names, invalid input,
    # denials, projected business errors, and everything else scrubbed
    # into the four reserved protocol codes.
    module Dispatch
      # What interceptors see: prepared canonical external data (IDs, not
      # loaded models), reduced actor identity, item annotations. Frozen.
      Record = Data.define(:kiosk, :item_name, :source, :params, :actor_identity, :annotations)

      # The single-use, thread-and-fiber-bound continuation handed to
      # around_dispatch. Expired in ensure when the interceptor returns —
      # a captured continuation cannot fire later, or from anywhere else.
      class Continuation
        def initialize(&block)
          @block = block
          @thread = Thread.current
          @fiber = Fiber.current
          @called = false
          @expired = false
        end

        def call
          unless Thread.current == @thread && Fiber.current == @fiber
            raise Dex::Authorize::EvaluationError,
              "around_dispatch continuation invoked from a different thread or fiber. " \
              "The continuation is bound to the dispatching execution context."
          end
          raise Dex::Authorize::EvaluationError, "around_dispatch continuation already called." if @called
          raise Dex::Authorize::EvaluationError, "around_dispatch continuation expired — it cannot outlive its interceptor." if @expired

          @called = true
          @block.call
        end

        def expire!
          @expired = true
        end

        def called? = @called
      end

      module_function

      def call(kiosk, external_name, params)
        dispatch_id = Dex::Id.generate("dsp_")
        item = kiosk._effective_items[external_name.to_s]
        source = item&.source

        notify_started(kiosk, dispatch_id, external_name, source)
        started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        outcome = dispatch(kiosk, item, external_name, params, dispatch_id)

        duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
        notify_finished(kiosk, dispatch_id, external_name, source, outcome, duration)
        outcome
      end

      def dispatch(kiosk, item, external_name, params, dispatch_id)
        # Unknown, invisible, and visibility-failure converge on one
        # scrubbed branch — a control-flow guarantee.
        return unknown_item(kiosk, external_name) unless item &&
          visible?(kiosk, item, dispatch_id)

        return err(kiosk, :dispatch_failed, "Dispatch failed.") unless stance_ok?(item)

        prepared = prepare_input(kiosk, item, params)
        return prepared[:error] if prepared[:error]

        run_intercepted(kiosk, item, prepared, dispatch_id)
      rescue => e
        notify_failed(kiosk, dispatch_id, external_name, e)
        err(kiosk, :dispatch_failed, "Dispatch failed.")
      end

      # --- visibility ---

      def visible?(kiosk, item, dispatch_id)
        result = case item.visible
        when true then true
        when Proc then item.visible.call(Dex.principal)
        when :authorized then authorized_visibility(item)
        when Hash then check_visibility(kiosk, item)
        end

        case result
        when true then true
        when false then false
        else
          raise Dex::Authorize::EvaluationError,
            "visibility for #{item.name.inspect} returned #{result.inspect}, expected true/false"
        end
      rescue => e
        # Fail closed; the real error goes to instrumentation only. This
        # must not kiosk as dispatch_failed — that would reveal the name
        # exists.
        notify_failed(kiosk, dispatch_id, item.name, e)
        false
      end

      # One decision for "may this principal run it at all": the
      # evaluator's own targetless checks, not a second implementation.
      def authorized_visibility(item)
        Dex::Authorize::Evaluator.targetless_allowed?(item.source)
      end

      def check_visibility(kiosk, item)
        bridge = Dex::Authorize.bridge_for(item.source)
        unless bridge
          raise Dex::Authorize::EvaluationError,
            "#{item.name.inspect} uses visible: { subject:, to: } but no bridge is configured. " \
            "Set config.authorize_with."
        end

        check = Dex::Authorize::Check.new(
          principal: Dex.principal, operation: item.source, kind: :class,
          action: item.visible[:to], target: nil, subject: item.visible[:subject],
          policy: nil, namespace: nil,
          policy_context: Dex::Authorize.context_snapshot(bridge),
          prop: nil, annotations: item.annotations
        )
        Dex::Authorize::Evaluator.ask_bridge(bridge, check)
      end

      def stance_ok?(item)
        return true unless item.operation?

        item.source.authorization != :undeclared
      end

      # --- input preparation ---

      def prepare_input(kiosk, item, params)
        case item.kind
        when :operation
          { params: Dex::Input.prepare(item.source, params, projection: item.params, values: :strict) }
        when :query
          prepared = Dex::Input.prepare(item.source, params,
            projection: item.params + %i[sort limit offset], values: :strict)
          pagination = Dex::Input.pagination(
            limit: prepared.delete(:limit), offset: prepared.delete(:offset),
            default_limit: item.limit, max_offset: item.max_offset
          )
          validate_sort_projection!(kiosk, item, prepared[:sort])
          { params: prepared, pagination: pagination }
        when :explain
          { params: Dex::Input.prepare(kiosk, params, projection: item.params, values: :strict) }
        end
      rescue Dex::InvalidInput => e
        { error: err(kiosk, :invalid_params, e.message) }
      end

      def validate_sort_projection!(kiosk, item, sort)
        return if sort.nil?

        bare = sort.to_s.delete_prefix("-").to_sym
        allowed = item.only_sorts || item.source._sort_registry.keys
        return if allowed.include?(bare)

        raise Dex::InvalidInput.new(
          "#{item.name} received an invalid sort. Valid sorts: " \
          "#{allowed.map(&:inspect).join(", ")}.",
          path: "$.sort", expected: "sort name"
        )
      end

      # --- interceptors + execution ---

      def run_intercepted(kiosk, item, prepared, dispatch_id)
        record = Record.new(
          kiosk: kiosk,
          item_name: item.name,
          source: item.source,
          params: Dex::Deep.frozen_copy(prepared[:params]),
          actor_identity: Dex::Authorize.reduced_identity,
          annotations: item.annotations
        ).freeze

        execute = -> { execute_item(kiosk, item, prepared, dispatch_id) }
        chain = kiosk._effective_interceptors.reverse.reduce(execute) do |inner, interceptor|
          -> { run_interceptor(kiosk, item, interceptor, record, inner, dispatch_id) }
        end

        chain.call
      end

      def run_interceptor(kiosk, item, interceptor, record, inner, dispatch_id)
        continuation = Continuation.new(&inner)
        inner_outcome = nil

        result = begin
          wrapped = lambda do
            inner_outcome = continuation.call
          end
          interceptor.call(record, &wrapped)
        rescue => e
          notify_failed(kiosk, dispatch_id, item.name, e)
          return err(kiosk, :dispatch_failed, "Dispatch failed.")
        ensure
          continuation.expire!
        end

        # Pass-through: the interceptor returned the continuation's own
        # outcome. Anything else is interceptor-origin and may only use
        # kiosk-declared codes.
        return result if !inner_outcome.nil? && result.equal?(inner_outcome)

        validate_interceptor_result(kiosk, item, result, dispatch_id)
      end

      # Interceptor-origin results pass through the same output protection
      # as normal dispatch: Ok values are strict-projected and returns:-
      # validated; Err codes must be kiosk-declared and are rebuilt from
      # the declared static message — an interceptor's runtime message or
      # details never cross the boundary.
      def validate_interceptor_result(kiosk, item, result, dispatch_id)
        case result
        when Dex::Ok
          project_interceptor_ok(kiosk, item, result, dispatch_id)
        when Dex::Err
          declared_message = kiosk._effective_errors[result.code]
          if declared_message
            Dex::Err.new(Dex::Error.new(result.code, declared_message), source: item.source)
          else
            notify_failed(kiosk, dispatch_id, item.name,
              ArgumentError.new("interceptor returned undeclared code #{result.code.inspect}"))
            err(kiosk, :dispatch_failed, "Dispatch failed.")
          end
        else
          notify_failed(kiosk, dispatch_id, item.name,
            ArgumentError.new("interceptor returned #{result.class}, expected Dex::Ok or Dex::Err"))
          err(kiosk, :dispatch_failed, "Dispatch failed.")
        end
      end

      def project_interceptor_ok(kiosk, item, result, dispatch_id)
        strict = Dex::Wire::Strict.call(result.value)
        if item.returns && !(item.returns === strict)
          raise Dex::Authorize::EvaluationError,
            "interceptor Ok value does not match the declared returns: type"
        end

        Dex::Ok.new(strict, source: item.source)
      rescue => e
        notify_failed(kiosk, dispatch_id, item.name, e)
        err(kiosk, :dispatch_failed, "Dispatch failed.")
      end

      # --- execution + outcome projection ---

      def execute_item(kiosk, item, prepared, dispatch_id)
        case item.kind
        when :operation then execute_operation(kiosk, item, prepared, dispatch_id)
        when :query then execute_query(kiosk, item, prepared, dispatch_id)
        when :explain then execute_explain(kiosk, item, prepared, dispatch_id)
        end
      end

      def execute_operation(kiosk, item, prepared, dispatch_id)
        coerced = coerce_operation_params(item.source, prepared[:params])
        require_projected_params!(item, coerced)

        instance = item.source.new(**coerced)
        outcome = instance.call
        project_outcome(kiosk, item, outcome, dispatch_id)
      rescue Dex::NotAuthorized, Dex::Authorize::ScopedRefNotFound
        err(kiosk, :not_authorized, "Not authorized.")
      rescue Dex::InvalidInput => e
        err(kiosk, :invalid_params, e.message)
      rescue Literal::TypeError
        # Literal's message echoes the value — scrub it entirely.
        err(kiosk, :invalid_params, "Invalid parameters for #{item.name}.")
      rescue ArgumentError => e
        notify_failed(kiosk, dispatch_id, item.name, e)
        err(kiosk, :dispatch_failed, "Dispatch failed.")
      end

      # A required projected prop missing from the input is invalid input,
      # not the constructor's missing-keyword ArgumentError, which the
      # rescue below would report as a dispatch failure.
      def require_projected_params!(item, coerced)
        item.params.each do |name|
          next if coerced.key?(name)

          prop = item.source.literal_properties[name]
          next unless prop.required?

          expected = Dex::TypeSerializer.to_string(prop.type)
          raise Dex::InvalidInput.new("#{item.name} requires #{name.to_s.inspect} (#{expected}).",
            path: "$.#{name}", expected: expected)
        end
      end

      def coerce_operation_params(source, params)
        params.each_with_object({}) do |(name, raw), result|
          prop = source.literal_properties.find { |p| p.name == name }
          result[name] = source.send(:_coerce_serialized_input, prop, raw)
        end
      end

      def project_outcome(kiosk, item, outcome, dispatch_id)
        case outcome
        when Dex::Ok
          project_value(kiosk, item, outcome.value, dispatch_id)
        when Dex::Err
          project_error(kiosk, item, outcome, dispatch_id)
        else
          err(kiosk, :dispatch_failed, "Dispatch failed.")
        end
      end

      def project_value(kiosk, item, value, dispatch_id)
        serialized = (item.serialize == :value) ? value : item.serialize.call(value)
        strict = Dex::Wire::Strict.call(serialized)
        if item.returns && !(item.returns === strict)
          raise Dex::Authorize::EvaluationError,
            "serialized value does not match the declared returns: type"
        end

        Dex::Ok.new(strict, source: item.source)
      rescue => e
        notify_failed(kiosk, dispatch_id, item.name, e)
        err(kiosk, :dispatch_failed, "Dispatch failed.")
      end

      def project_error(kiosk, item, outcome, dispatch_id)
        projection = item.errors[outcome.code]
        unless projection
          notify_failed(kiosk, dispatch_id, item.name,
            ArgumentError.new("unprojected error code #{outcome.code.inspect}"))
          return err(kiosk, :dispatch_failed, "Dispatch failed.")
        end

        details = nil
        if projection[:details]
          details = Dex::Wire::Strict.call(projection[:details].call(outcome.details || {}))
        end

        Dex::Err.new(
          Dex::Error.new(outcome.code, projection[:message], details: details),
          source: item.source
        )
      rescue => e
        notify_failed(kiosk, dispatch_id, item.name, e)
        err(kiosk, :dispatch_failed, "Dispatch failed.")
      end

      # --- queries ---

      def execute_query(kiosk, item, prepared, dispatch_id)
        scoped = query_scope(kiosk, item)
        relation = build_query(item, prepared, scoped)

        pagination = prepared[:pagination]
        total = item.total ? relation.count : nil
        records = relation.offset(pagination[:offset]).limit(pagination[:limit]).to_a

        projected = records.map { |record| project_record(item, record) }

        Dex::Ok.new(
          {
            "records" => projected,
            "total" => total,
            "limit" => pagination[:limit],
            "offset" => pagination[:offset]
          },
          source: item.source
        )
      rescue Dex::InvalidInput => e
        err(kiosk, :invalid_params, e.message)
      rescue Dex::NotAuthorized
        err(kiosk, :not_authorized, "Not authorized.")
      rescue => e
        notify_failed(kiosk, dispatch_id, item.name, e)
        err(kiosk, :dispatch_failed, "Dispatch failed.")
      end

      # The item's authorized scope, validated: a provider that returns
      # nil (a policy scope with a missing branch) fails the dispatch
      # instead of running the query unscoped.
      def query_scope(kiosk, item)
        if item.scope.is_a?(Proc)
          return Dex::Authorize.validate_scope!(lambda_scope(item),
            provider: "#{item.name.inspect} scope: lambda")
        end

        bridge = Dex::Authorize.bridge_for(item.source)
        unless bridge.respond_to?(:scope)
          raise Dex::Authorize::EvaluationError,
            "#{item.name} uses scope: :authorized but #{bridge ? bridge.class : "no bridge"} " \
            "cannot provide scopes."
        end

        Dex::Authorize.validate_capabilities!(bridge,
          policy: item.policy, namespace: item.namespace,
          scope_type: item.scope_type, scope_name: item.scope_name)

        request = Dex::Authorize::ScopeRequest.new(
          principal: Dex.principal, source: kiosk, operation: item.source,
          purpose: :query, prop: nil, action: item.action, subject: item.subject,
          scope_type: item.scope_type, scope_name: item.scope_name,
          policy: item.policy, namespace: item.namespace,
          policy_context: Dex::Authorize.context_snapshot(bridge),
          annotations: item.annotations
        )
        Dex::Authorize.validate_scope!(bridge.scope(request), provider: "#{bridge.class}#scope")
      end

      def lambda_scope(item)
        (item.scope.arity == 1) ? item.scope.call(Dex.principal) : item.scope.call
      end

      def build_query(item, prepared, scoped)
        item.source.from_serialized(prepared[:params], scope: scoped).resolve
      end

      def project_record(item, record)
        serialized = (item.serialize == :value) ? record : item.serialize.call(record)
        strict = Dex::Wire::Strict.call(serialized)
        if item.returns && !(item.returns === strict)
          raise Dex::Authorize::EvaluationError,
            "serialized record does not match the declared returns: type"
        end

        strict
      end

      # --- explain item ---

      def execute_explain(kiosk, item, prepared, dispatch_id)
        params = prepared[:params]
        target_name = params[:name]
        target_params = params[:params] || {}
        target = kiosk._effective_items[target_name.to_s]

        # Same converged branch as dispatch: unknown, invisible, and
        # visibility failure are indistinguishable.
        return unknown_item(kiosk, target_name) unless target_name && target &&
          !target.explain? && visible?(kiosk, target, nil)

        info = explain_target(kiosk, target, target_params, dispatch_id)
        Dex::Ok.new(Dex::Wire::Strict.call(info), source: kiosk)
      end

      def explain_target(kiosk, target, target_params, dispatch_id)
        return explain_query(kiosk, target, target_params, dispatch_id) if target.query?

        prepared = begin
          Dex::Input.prepare(target.source, target_params, projection: target.params, values: :strict)
        rescue Dex::InvalidInput
          nil
        end

        instance = prepared && begin
          Dex::Authorize::Evaluator.preflight_instance(
            target.source, **coerce_operation_params(target.source, prepared)
          )
        rescue
          nil
        end

        explain_operation(target, instance)
      end

      # Guards are business state, so they are evaluated and reported only
      # for an authorized caller. Every denial has the same shape, whatever
      # its cause: invalid input, an unresolved scoped ref, a failed check.
      def explain_operation(target, instance)
        authorized = !instance.nil? && target.source.authorization != :undeclared &&
          Dex::Authorize::Evaluator.allowed?(instance)

        guards = if authorized
          Dex::Layer::Guard.new.evaluate_all(Dex::Execution.new(instance)).map do |result|
            { name: result[:name].to_s, passed: result[:passed] }
          end
        else
          []
        end

        callable = authorized && guards.all? { |g| g[:passed] }

        {
          "item" => target.name,
          "kind" => "operation",
          "authorized" => authorized,
          "callable" => callable,
          "executable" => callable,
          "guards" => guards
        }
      end

      # A query is executable when a call with these params would reach
      # the database: the input is valid and the authorized scope is
      # available. The relation is built the way dispatch builds it and
      # never loaded.
      def explain_query(kiosk, target, target_params, dispatch_id)
        prepared = prepare_input(kiosk, target, target_params)

        executable = !prepared[:error] && begin
          build_query(target, prepared, query_scope(kiosk, target))
          true
        rescue Dex::InvalidInput
          false
        rescue => e
          notify_failed(kiosk, dispatch_id, target.name, e)
          false
        end

        { "item" => target.name, "kind" => "query", "executable" => executable }
      end

      # --- outcomes + instrumentation ---

      def unknown_item(kiosk, name)
        err(kiosk, :unknown_item, "Unknown item #{name.to_s.inspect}.")
      end

      def err(kiosk, code, message)
        Dex::Err.new(Dex::Error.new(code, message), source: kiosk)
      end

      def classification(outcome)
        case outcome
        when Dex::Ok then :ok
        when Dex::Err
          case outcome.code
          when :unknown_item then :unknown
          when :invalid_params then :invalid
          when :not_authorized then :denied
          when :dispatch_failed then :failed
          else :error
          end
        end
      end

      def notify_started(kiosk, dispatch_id, name, source)
        Dex::Instrumentation.notify(:kiosk_dispatch_started,
          dispatch_id: dispatch_id,
          kiosk: kiosk.name || kiosk.to_s,
          item: name.to_s,
          source: source && (source.name || source.to_s),
          trace_id: Dex::Trace.trace_id,
          actor: Dex::Authorize.reduced_identity)
      end

      def notify_finished(kiosk, dispatch_id, name, source, outcome, duration)
        Dex::Instrumentation.notify(:kiosk_dispatch_finished,
          dispatch_id: dispatch_id,
          kiosk: kiosk.name || kiosk.to_s,
          item: name.to_s,
          source: source && (source.name || source.to_s),
          outcome: classification(outcome),
          code: outcome.is_a?(Dex::Err) ? outcome.code : nil,
          duration: duration,
          trace_id: Dex::Trace.trace_id,
          actor: Dex::Authorize.reduced_identity)
      end

      def notify_failed(kiosk, dispatch_id, name, error)
        Dex::Instrumentation.notify(:kiosk_dispatch_failed,
          dispatch_id: dispatch_id,
          kiosk: kiosk.name || kiosk.to_s,
          item: name.to_s,
          error_class: error.class.name,
          path: error.respond_to?(:path) ? error.path : nil,
          trace_id: Dex::Trace.trace_id,
          actor: Dex::Authorize.reduced_identity)
      end
    end
  end
end
