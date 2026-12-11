# frozen_string_literal: true

require "active_support/core_ext/string/inflections"

module Dex
  # The authorization contract and plumbing. Dex never decides what
  # "admin" means — a bridge (Dex::Authorize::ActionPolicy,
  # Dex::Authorize::Pundit, or any object implementing allowed?(check))
  # provides the decisions; Dex owns when they are asked and what happens
  # on denial.
  module Authorize
    # A single permission question handed to the bridge.
    Check = Data.define(:principal, :operation, :kind, :action, :target, :subject,
      :policy, :namespace, :policy_context, :prop, :annotations)

    # A request for an authorized relation (scoped refs, kiosk queries).
    ScopeRequest = Data.define(:principal, :source, :operation, :purpose, :prop,
      :action, :subject, :scope_type, :scope_name, :policy, :namespace,
      :policy_context, :annotations)

    # An authorization malfunction: bridge misbehavior, a block that
    # returned a non-boolean or called error!/success!, a broken
    # authorization_context provider, missing configuration. Deliberately
    # neither a Dex::Error (instance call would convert it into a
    # pattern-matchable business Err) nor a NotAuthorized (denial is a
    # decision; this is a failure to decide).
    class EvaluationError < StandardError; end

    # Internal: a scoped ref that did not resolve under the current
    # principal's scope. Publicly indistinguishable from nonexistence —
    # kiosks and workers act on this type, never on its message.
    class ScopedRefNotFound < StandardError
      attr_reader :operation, :prop, :model

      def initialize(operation:, prop:, model:)
        @operation = operation
        @prop = prop
        @model = model
        super("Couldn't find #{model} for #{operation} prop :#{prop} within the current principal's scope.")
      end
    end

    # One authorize declaration, frozen. kind: :record (prop check),
    # :class (targetless subject check), or :block.
    Declaration = Data.define(:kind, :prop, :action, :subject, :policy, :namespace, :name, :block) do
      # Identity for same-class duplicate detection and child in-place override.
      def key
        case kind
        when :record then [:record, prop, action]
        when :class then [:class, subject, action]
        when :block then [:block, name]
        end
      end
    end

    # Marker for "authorize false" — clears every declaration so far.
    RESET = :_authorize_reset

    OPTIONAL_CHECK_FIELDS = %i[policy namespace].freeze
    OPTIONAL_SCOPE_FIELDS = %i[policy namespace scope_type scope_name].freeze

    class << self
      # The bridge for a class: nearest authorize_with in the hierarchy,
      # falling back to the global configuration.
      def bridge_for(klass)
        (klass.respond_to?(:authorize_with) ? klass.authorize_with : nil) ||
          Dex.configuration.authorize_with
      end

      def validate_bridge!(bridge, context)
        if bridge.is_a?(Proc)
          raise ArgumentError,
            "#{context} must be an object implementing allowed?(check), got a #{bridge.lambda? ? "lambda" : "Proc"}. " \
            "Wrap the logic in a bridge class."
        end
        unless bridge.respond_to?(:allowed?)
          raise ArgumentError,
            "#{context} must implement allowed?(check), got #{bridge.inspect}."
        end

        bridge
      end

      # Snapshot the app's authorization context once per evaluation:
      # validated as a Hash, checked against the bridge's reserved
      # principal key, deep-frozen. Every check in the evaluation sees the
      # same context.
      def context_snapshot(bridge)
        provider = Dex.configuration.authorization_context
        return EMPTY_CONTEXT unless provider

        value = begin
          provider.call
        rescue => e
          raise EvaluationError,
            "authorization_context provider raised #{e.class}: #{e.message}"
        end

        unless value.is_a?(Hash)
          raise EvaluationError,
            "authorization_context provider must return a Hash, got #{value.class}."
        end

        reserved = bridge.respond_to?(:reserved_context_key) ? bridge.reserved_context_key : nil
        if reserved && (value.key?(reserved) || value.key?(reserved.to_s))
          raise EvaluationError,
            "authorization_context must not set #{reserved.inspect} — " \
            "#{bridge.class} reserves it for the principal."
        end

        snapshot_copy(value)
      end

      # Immutable snapshot without touching provider-owned state:
      # containers and strings are copied and the copies frozen; other
      # leaf objects pass through unfrozen — freezing an application
      # object in place would mutate state outside Dex.
      def snapshot_copy(value)
        case value
        when Hash then value.to_h { |k, v| [k, snapshot_copy(v)] }.freeze
        when Array then value.map { |v| snapshot_copy(v) }.freeze
        when String then value.dup.freeze
        else value
        end
      end

      # Adapters declare which optional request fields they honor;
      # anything else present on a check/request is a prescriptive error,
      # never a silent no-op. Bridges without a capability declaration
      # accept everything.
      def validate_capabilities!(bridge, fields)
        return unless bridge.respond_to?(:capabilities)

        supported = bridge.capabilities
        unsupported = fields.reject { |field, value| value.nil? || supported.include?(field) }.keys
        return if unsupported.empty?

        raise EvaluationError,
          "#{bridge.class} does not support #{unsupported.map(&:inspect).join(", ")}. " \
          "Supported optional fields: #{supported.map(&:inspect).join(", ")}. " \
          "Remove the unsupported option(s) or switch to a bridge that honors them."
      end

      # A scope provider (a bridge's scope, a Kiosk scope: lambda) must
      # return a queryable scope. nil is a failure to decide and never
      # means "unscoped"; an empty scope authorizes no rows. Returns the
      # normalized scope.
      def validate_scope!(scoped, provider:, model: nil)
        normalized = Dex::Query::Backend.normalize_scope(scoped)
        unless normalized.respond_to?(:klass)
          raise EvaluationError,
            "#{provider} must return a queryable scope (ActiveRecord relation or " \
            "Mongoid criteria), got #{scoped.class}. Return an empty scope " \
            "(Model.none) to authorize no rows."
        end
        if model && normalized.klass != model
          raise EvaluationError,
            "#{provider} returned a #{normalized.klass} scope, expected #{model}."
        end

        normalized
      end

      # The action for a class when no explicit to: was given —
      # ActiveSupport underscore of the demodulized class name.
      def derived_action(klass)
        name = klass.name
        unless name
          raise EvaluationError,
            "#{klass.inspect} is anonymous, so no action can be derived. " \
            "Protected anonymous operations must pass to: explicitly."
        end

        name.demodulize.underscore.to_sym
      end

      def normalize_action(value, context)
        unless value.is_a?(Symbol) || value.is_a?(String)
          raise ArgumentError, "#{context} to: must be a Symbol or String, got #{value.inspect}."
        end

        action = value.to_s.delete_suffix("?")
        raise ArgumentError, "#{context} to: must not be blank." if action.empty?

        action.to_sym
      end

      # Reduced identity — the only actor data that enters exceptions,
      # envelopes, and instrumentation payloads.
      def reduced_identity(descriptor = Dex.actor)
        return nil unless descriptor

        { type: descriptor[:type], id: descriptor[:id] }.compact
      end

      # Target descriptor for NotAuthorized: class name plus an optional
      # strictly-serialized id. Never assumes targets have ids.
      def target_descriptor(target)
        return nil if target.nil?
        return { class: target.name } if target.is_a?(Class) || target.is_a?(Module)

        descriptor = { class: target.class.name }
        if target.respond_to?(:id)
          id = begin
            target.id
          rescue
            nil
          end
          descriptor[:id] = id.to_s if id.is_a?(String) || id.is_a?(Symbol) || id.is_a?(Integer)
        end
        descriptor.compact
      end
    end

    EMPTY_CONTEXT = {}.freeze

    # Class-level DSL extended onto Dex::Operation.
    module DSL
      # authorize :order                          — record-level check
      # authorize :order, to: :cancel, with: P    — explicit action/policy
      # authorize                                 — targetless, subject = class
      # authorize subject: Order, to: :cancel     — targetless, explicit subject
      # authorize { principal.admin? }            — one unnamed block
      # authorize as: :staff_only do ... end      — named block
      # authorize false                           — clear everything so far
      def authorize(*args, subject: nil, to: nil, with: nil, namespace: nil, as: nil, &block)
        if args == [false]
          _authorize_validate_no_options!(subject, to, with, namespace, as, block)
          _authorize_events << Authorize::RESET
          return
        end

        declaration = _authorize_build_declaration(args, subject, to, with, namespace, as, block)
        _authorize_check_duplicate!(declaration)
        _authorize_events << declaration
        nil
      end

      # Per-hierarchy bridge override, inherited.
      def authorize_with(bridge = nil)
        if bridge
          Authorize.validate_bridge!(bridge, "authorize_with")
          @_authorize_bridge = bridge
        end
        return @_authorize_bridge if defined?(@_authorize_bridge) && @_authorize_bridge

        superclass.respond_to?(:authorize_with) ? superclass.authorize_with : nil
      end

      # :undeclared — no stance; kiosks refuse, internal calls work.
      # :protected — declarations present; the evaluator enforces them.
      # :open — authorize false; explicitly opted out.
      def authorization
        events = _authorize_all_events
        return :undeclared if events.empty?

        _authorize_declarations.any? ? :protected : :open
      end

      # Effective declarations: inherited parent-first, reset-aware,
      # child redeclarations replacing parents in place.
      def _authorize_declarations
        resolved = {}
        _authorize_all_events.each do |event|
          if event == Authorize::RESET
            resolved.clear
          else
            resolved[event.key] = event
          end
        end
        resolved.values
      end

      def _authorize_all_events
        klass = self
        chain = []
        while klass
          own = klass.instance_variable_get(:@_authorize_events)
          chain.unshift(*own) if own
          klass = klass.superclass
        end
        chain
      end

      private

      def _authorize_events
        @_authorize_events ||= []
      end

      public

      # Preflight: may the current principal run this? :undeclared is
      # never blessed by preflight — only direct internal calls work.
      # Scoped refs count: one that does not resolve under the current
      # principal is a denial, also on an :open operation.
      def authorized?(**kwargs)
        return false if authorization == :undeclared
        return true if authorization == :open && Authorize::RefResolver.scoped_ref_props(self).empty?

        Authorize::Evaluator.allowed?(Authorize::Evaluator.preflight_instance(self, **kwargs))
      rescue Authorize::ScopedRefNotFound
        false
      end

      # Externally executable: declared stance AND authorized AND guards
      # pass. One instance backs both evaluations — no duplicated scoped
      # lookups or policy calls.
      def executable?(**kwargs)
        return false if authorization == :undeclared

        instance = Authorize::Evaluator.preflight_instance(self, **kwargs)
        return false unless Authorize::Evaluator.allowed?(instance)

        Layer::Guard.new.evaluate(Execution.new(instance)).empty?
      rescue Authorize::ScopedRefNotFound
        false
      end

      private

      def _authorize_validate_no_options!(subject, to, with, namespace, as, block)
        return if subject.nil? && to.nil? && with.nil? && namespace.nil? && as.nil? && block.nil?

        raise ArgumentError,
          "authorize false clears all declarations and takes no other arguments."
      end

      def _authorize_build_declaration(args, subject, to, with, namespace, as, block) # rubocop:disable Metrics/MethodLength
        if args.size > 1
          raise ArgumentError,
            "authorize takes at most one prop name, got: #{args.map(&:inspect).join(", ")}."
        end
        if with && !with.is_a?(Class)
          raise ArgumentError, "authorize with: must be a policy Class, got #{with.inspect}."
        end
        if namespace && !namespace.is_a?(Module)
          raise ArgumentError, "authorize namespace: must be a Module, got #{namespace.inspect}."
        end

        action = to.nil? ? nil : Authorize.normalize_action(to, "authorize")

        if block
          _authorize_block_declaration(args, subject, with, namespace, as, action, block)
        elsif args.any?
          _authorize_record_declaration(args.first, subject, with, namespace, as, action)
        else
          _authorize_class_declaration(subject, with, namespace, as, action)
        end
      end

      def _authorize_block_declaration(args, subject, with, namespace, as, action, block)
        unless args.empty? && subject.nil? && with.nil? && namespace.nil? && action.nil?
          raise ArgumentError,
            "authorize with a block takes only as: — the block itself decides. " \
            "Use separate authorize declarations for bridge checks."
        end
        if as && !as.is_a?(Symbol)
          raise ArgumentError, "authorize as: must be a Symbol, got #{as.inspect}."
        end

        Authorize::Declaration.new(kind: :block, prop: nil, action: nil, subject: nil,
          policy: nil, namespace: nil, name: as, block: block).freeze
      end

      def _authorize_record_declaration(prop, subject, with, namespace, as, action)
        unless prop.is_a?(Symbol)
          raise ArgumentError, "authorize expects a prop name Symbol, got #{prop.inspect}."
        end
        if subject || as
          raise ArgumentError,
            "authorize :#{prop} is a record-level check — subject: and as: do not apply."
        end
        unless literal_properties.any? { |p| p.name == prop }
          raise ArgumentError,
            "authorize references undeclared prop :#{prop}. Declare the prop before authorize."
        end

        Authorize::Declaration.new(kind: :record, prop: prop, action: action, subject: nil,
          policy: with, namespace: namespace, name: nil, block: nil).freeze
      end

      def _authorize_class_declaration(subject, with, namespace, as, action)
        if as
          raise ArgumentError, "authorize as: requires a block."
        end
        if subject && !(subject.is_a?(Class) || subject.is_a?(Module))
          raise ArgumentError, "authorize subject: must be a Class or Module, got #{subject.inspect}."
        end

        Authorize::Declaration.new(kind: :class, prop: nil, action: action,
          subject: subject || :self, policy: with, namespace: namespace, name: nil, block: nil).freeze
      end

      def _authorize_check_duplicate!(declaration)
        own = _authorize_events
        last_reset = own.rindex(Authorize::RESET)
        current = last_reset ? own[(last_reset + 1)..] : own
        return unless current.any? { |event| event != Authorize::RESET && event.key == declaration.key }

        raise ArgumentError, _authorize_duplicate_message(declaration)
      end

      def _authorize_duplicate_message(declaration)
        case declaration.kind
        when :record
          "#{Dex.label(self)} already declares authorize :#{declaration.prop}" \
            "#{" to: :#{declaration.action}" if declaration.action}. " \
            "A prop+action pair can only be declared once per class; subclasses may redeclare it to override."
        when :class
          "#{Dex.label(self)} already declares this targetless authorize. " \
            "Declare each subject+action pair once per class."
        when :block
          if declaration.name
            "#{Dex.label(self)} already declares authorize as: :#{declaration.name}. " \
              "Block names must be unique within a class; subclasses may redeclare them to override."
          else
            "#{Dex.label(self)} already declares an unnamed authorize block. " \
              "Name additional blocks with authorize as: :name."
          end
        end
      end
    end

    # Included into Dex::Operation: wires the executor-owned evaluator into
    # Executable#call!.
    module InstanceMethods
      private

      def _authorize!(ctx)
        Evaluator.call!(self, phase: :execute, execution_id: ctx.id)
      end
    end
  end
end

require_relative "authorize/evaluator"
require_relative "authorize/ref_resolver"
require_relative "authorize/pundit"
require_relative "authorize/action_policy"
