# frozen_string_literal: true

require "time"
require "json"

module Dex
  class Lifecycle
    StateDef = Data.define(:name, :initial)
    TransitionDef = Data.define(:name, :from, :to)
    GuardDef = Data.define(:transition, :code, :message, :block)
    CallbackDef = Data.define(:transition, :timing, :block)
    HistoryEntry = Data.define(:state, :via, :at, :meta, :trace)
    StagedTransition = Data.define(:name, :meta, :from, :to, :trace_snapshot)
    Contract = Data.define(:states, :initial_state, :transitions, :guards)

    class ConcurrentTransition < Dex::Error
      def initialize(message)
        super(:concurrent_transition, message)
      end
    end

    extend Registry

    class << self
      # --- model ---

      def model(klass = nil, column: nil)
        if klass.nil?
          if column
            raise ArgumentError,
              "model(column: #{column.inspect}) requires the model class: `model Order, column: #{column.inspect}`"
          end
          return _model_class
        end

        raise ArgumentError, "model must be a Class, got #{klass.inspect}" unless klass.is_a?(Class)

        if column && !column.is_a?(Symbol)
          raise ArgumentError, "model column: must be a Symbol, got #{column.inspect}"
        end

        if instance_variable_defined?(:@_model_class) && @_model_class && !instance_variable_defined?(:@_inherited_model)
          raise ArgumentError,
            "#{name || "Lifecycle"} already declares model #{@_model_class}. " \
              "Only one model declaration per lifecycle class."
        end

        @_model_class = klass
        @_state_column = column || :state
        remove_instance_variable(:@_inherited_model) if instance_variable_defined?(:@_inherited_model)
        klass
      end

      def _model_class
        return @_model_class if instance_variable_defined?(:@_model_class) && @_model_class

        if superclass.respond_to?(:_model_class) && superclass != Dex::Lifecycle
          parent = superclass._model_class
          if parent
            @_model_class = parent
            @_state_column = superclass.state_column
            @_inherited_model = true
            parent
          end
        end
      end

      def model_class
        _model_class
      end

      def state_column
        return @_state_column if instance_variable_defined?(:@_state_column) && @_state_column

        if superclass.respond_to?(:state_column) && superclass != Dex::Lifecycle
          superclass.state_column
        else
          :state
        end
      end

      # --- history ---

      def history(column = nil, seed_initial: nil)
        if column.nil?
          unless seed_initial.nil?
            raise ArgumentError,
              "history(seed_initial: #{seed_initial.inspect}) requires the column name: " \
                "`history :transitions, seed_initial: #{seed_initial.inspect}`"
          end
          return _history_column
        end

        raise ArgumentError, "history column must be a Symbol, got #{column.inspect}" unless column.is_a?(Symbol)

        unless seed_initial.nil? || [true, false].include?(seed_initial)
          raise ArgumentError, "history seed_initial: must be true or false, got #{seed_initial.inspect}"
        end

        if instance_variable_defined?(:@_history_column) && @_history_column
          raise ArgumentError,
            "#{name || "Lifecycle"} already declares history :#{@_history_column}. " \
              "Only one history declaration per lifecycle class."
        end

        @_history_column = column
        @_history_seed_initial = seed_initial.nil? ? false : seed_initial
      end

      def _history_column
        return @_history_column if instance_variable_defined?(:@_history_column) && @_history_column

        if superclass.respond_to?(:_history_column) && superclass != Dex::Lifecycle
          superclass._history_column
        end
      end

      def history_column
        _history_column
      end

      def history_seed_initial?
        return @_history_seed_initial if instance_variable_defined?(:@_history_seed_initial)

        if superclass.respond_to?(:history_seed_initial?) && superclass != Dex::Lifecycle
          superclass.history_seed_initial?
        else
          false
        end
      end

      # --- state ---

      STATE_VALID_OPTS = %i[initial].freeze

      def state(name, **opts)
        raise ArgumentError, "state name must be a Symbol, got #{name.class} #{name.inspect}" unless name.is_a?(Symbol)

        unknown = opts.keys - STATE_VALID_OPTS
        if unknown.any?
          raise ArgumentError, "unknown option #{unknown.first.inspect} for state. Valid: :initial"
        end

        initial = opts.fetch(:initial, false)
        unless [true, false].include?(initial)
          raise ArgumentError, "state :#{name} initial: must be true or false, got #{initial.inspect}"
        end

        if _own_states.any? { |s| s.name == name }
          raise ArgumentError, "duplicate state :#{name} in #{self.name || "Lifecycle"}"
        end

        if _parent_states.any? { |s| s.name == name }
          raise ArgumentError,
            "#{self.name || "Lifecycle"} re-declares state :#{name}, which is already declared on " \
              "#{_parent_lifecycle_name}. State re-declaration is not supported. Declare new states " \
              "only, or redesign the parent class."
        end

        _own_states << StateDef.new(name: name, initial: initial)
      end

      def _own_states
        @_own_states ||= []
      end

      def _parent_states
        return [] unless superclass.respond_to?(:states_defs, true) && superclass != Dex::Lifecycle

        superclass.states_defs
      end

      def _parent_lifecycle_name
        superclass.name || "parent lifecycle"
      end

      def states_defs
        _parent_states + _own_states
      end

      def states
        states_defs.map(&:name)
      end

      def initial_state
        found = states_defs.select(&:initial)
        case found.size
        when 0 then nil
        when 1 then found.first.name
        else
          raise ArgumentError,
            "#{name || "Lifecycle"} declares #{found.size} initial states: " \
              "#{found.map { |s| ":#{s.name}" }.join(", ")}. Exactly one initial state is required."
        end
      end

      # --- transition ---

      def transition(name, from:, to:)
        raise ArgumentError, "transition name must be a Symbol, got #{name.inspect}" unless name.is_a?(Symbol)

        if name.to_s.end_with?("?", "!")
          raise ArgumentError,
            "transition name :#{name} must not end with `?` or `!` -- those suffixes are reserved " \
              "for the safe/can/bang dispatch on `record.lifecycle.<name>` / `<name>!` / `can_<name>?`."
        end

        if Accessor.method_defined?(name) || Accessor.private_method_defined?(name)
          raise ArgumentError,
            "#{self.name || "Lifecycle"} declares transition :#{name}, but :#{name} is a reserved " \
              "lifecycle method (defined on Dex::Lifecycle::Accessor or its ancestors, including " \
              "Object). The safe form `record.lifecycle.#{name}` would never dispatch to the " \
              "transition. Choose a different name."
        end

        unless to.is_a?(Symbol)
          raise ArgumentError, "transition :#{name} to: must be a single state, got #{to.class}"
        end

        from_arr = Array(from)
        if from_arr.empty?
          raise ArgumentError, "transition :#{name} requires from:"
        end

        invalid = from_arr.reject { |f| f.is_a?(Symbol) }
        if invalid.any?
          raise ArgumentError, "transition :#{name} from: must be a symbol or array of symbols"
        end

        if _own_transitions.any? { |t| t.name == name }
          raise ArgumentError, "duplicate transition :#{name} in #{self.name || "Lifecycle"}"
        end

        if _parent_transitions.any? { |t| t.name == name }
          raise ArgumentError,
            "#{self.name || "Lifecycle"} re-declares transition :#{name}, which is already declared " \
              "on #{_parent_lifecycle_name}. Transition re-declaration is not supported. To extend " \
              "the reachable from: states, widen the declaration on the parent class."
        end

        _own_transitions << TransitionDef.new(name: name, from: from_arr.freeze, to: to)
      end

      def _own_transitions
        @_own_transitions ||= []
      end

      def _parent_transitions
        return [] unless superclass.respond_to?(:transitions_defs) && superclass != Dex::Lifecycle

        superclass.transitions_defs
      end

      def transitions_defs
        _parent_transitions + _own_transitions
      end

      alias_method :transitions, :transitions_defs

      def transition_names
        transitions_defs.map(&:name)
      end

      def find_transition(name)
        transitions_defs.find { |t| t.name == name }
      end

      # --- guard ---

      def guard(transition_name, code, message = nil, &block)
        unless transition_name.is_a?(Symbol)
          raise ArgumentError, "guard transition must be a Symbol, got #{transition_name.inspect}"
        end
        raise ArgumentError, "guard code must be a Symbol, got #{code.inspect}" unless code.is_a?(Symbol)
        raise ArgumentError, "guard :#{code} requires a block" unless block

        if message && !message.is_a?(String)
          raise ArgumentError, "guard :#{code} message must be a String, got #{message.inspect}"
        end

        if _own_guards.any? { |g| g.transition == transition_name && g.code == code }
          raise ArgumentError,
            "duplicate guard :#{code} on transition :#{transition_name} in #{name || "Lifecycle"}"
        end

        if _parent_guards.any? { |g| g.transition == transition_name && g.code == code }
          raise ArgumentError,
            "#{name || "Lifecycle"} re-declares guard :#{code} on transition :#{transition_name}, " \
              "which is already declared on #{_parent_lifecycle_name}. Guard codes must be unique " \
              "per transition across the inheritance chain. Choose a different code."
        end

        _own_guards << GuardDef.new(transition: transition_name, code: code, message: message, block: block)
      end

      def _own_guards
        @_own_guards ||= []
      end

      def _parent_guards
        return [] unless superclass.respond_to?(:guards_defs) && superclass != Dex::Lifecycle

        superclass.guards_defs
      end

      def guards_defs
        _parent_guards + _own_guards
      end

      def guards_for(transition_name)
        guards_defs.select { |g| g.transition == transition_name }
      end

      # --- callbacks ---

      def before(transition_name, &block)
        _register_callback(transition_name, :before, block)
      end

      def after(transition_name, &block)
        _register_callback(transition_name, :after, block)
      end

      def _register_callback(transition_name, timing, block)
        unless transition_name.is_a?(Symbol)
          raise ArgumentError, "#{timing} transition must be a Symbol, got #{transition_name.inspect}"
        end
        raise ArgumentError, "#{timing} :#{transition_name} requires a block" unless block

        _own_callbacks << CallbackDef.new(transition: transition_name, timing: timing, block: block)
      end

      def _own_callbacks
        @_own_callbacks ||= []
      end

      def _parent_callbacks
        return [] unless superclass.respond_to?(:callbacks_defs) && superclass != Dex::Lifecycle

        superclass.callbacks_defs
      end

      def callbacks_defs
        _parent_callbacks + _own_callbacks
      end

      def callbacks_for(transition_name, timing)
        specific = callbacks_defs.select { |c| c.transition == transition_name && c.timing == timing }
        any = callbacks_defs.select { |c| c.transition == :any && c.timing == timing }
        specific + any
      end

      # --- finalization ---

      def finalize!
        return if defined?(@_finalized) && @_finalized == :done

        @_finalized = :in_progress
        _validate_finalization!
        @_finalized = :done
      end

      def finalized?
        defined?(@_finalized) && @_finalized == :done
      end

      def _validate_finalization!
        raise ArgumentError, "#{name || "Lifecycle"} must declare `model`" unless _model_class

        # initial_state raises on multiple
        unless initial_state
          raise ArgumentError,
            "#{name || "Lifecycle"} declares no initial state. Exactly one initial state is required."
        end

        state_names = states.to_set

        transitions_defs.each do |t|
          t.from.each do |f|
            unless state_names.include?(f)
              raise ArgumentError,
                "#{name || "Lifecycle"} declares transition :#{t.name} with from: :#{f}, but :#{f} is " \
                  "not a declared state. Declared states: #{state_names.map(&:to_s).join(", ")}."
            end
          end

          unless state_names.include?(t.to)
            raise ArgumentError,
              "#{name || "Lifecycle"} declares transition :#{t.name} with to: :#{t.to}, but :#{t.to} is " \
                "not a declared state. Declared states: #{state_names.map(&:to_s).join(", ")}."
          end
        end

        transition_name_set = transition_names.to_set

        guards_defs.each do |g|
          unless transition_name_set.include?(g.transition)
            raise ArgumentError,
              "#{name || "Lifecycle"} declares guard :#{g.code} on transition :#{g.transition}, but " \
                ":#{g.transition} is not a declared transition."
          end
        end

        callbacks_defs.each do |c|
          next if c.transition == :any

          unless transition_name_set.include?(c.transition)
            raise ArgumentError,
              "#{name || "Lifecycle"} declares #{c.timing} :#{c.transition}, but :#{c.transition} is " \
                "not a declared transition."
          end
        end
      end

      def mixin
        finalize!
        Mixin.build(self)
      end

      # Effective state of a record: the state column, falling back to the
      # initial state for legacy rows persisted before the column existed.
      def current_state_for(record)
        record.read_attribute(state_column)&.to_s || initial_state.to_s
      end

      def _backend
        @_dex_lifecycle_backend if instance_variable_defined?(:@_dex_lifecycle_backend)
      end

      def update_attrs_for(transition_name, meta: nil, to: nil)
        finalize!
        UpdateAll.build(self, transition_name, meta: meta, to: to)
      end

      def contract
        finalize!
        Contract.new(
          states: states,
          initial_state: initial_state,
          transitions: transitions_defs,
          guards: guards_defs.group_by(&:transition).transform_values { |gs| gs.map(&:code) }
        )
      end

      def to_h
        Export.build_hash(self)
      end

      def to_json_schema
        Export.build_json_schema(self)
      end

      def export(format: :hash)
        unless %i[hash json_schema].include?(format)
          raise ArgumentError, "unknown format: #{format.inspect}. Known: :hash, :json_schema"
        end

        sorted = registry.select(&:name).sort_by(&:name)
        sorted.map do |klass|
          case format
          when :hash then klass.to_h
          when :json_schema then klass.to_json_schema
          end
        end
      end
    end
  end
end

require_relative "lifecycle/history"
require_relative "lifecycle/runner"
require_relative "lifecycle/accessor"
require_relative "lifecycle/stage_proxy"
require_relative "lifecycle/backend"
require_relative "lifecycle/backend/sql"
require_relative "lifecycle/backend/sqlite"
require_relative "lifecycle/backend/postgres"
require_relative "lifecycle/backend/mysql"
require_relative "lifecycle/backend/mongoid"
require_relative "lifecycle/mixin"
require_relative "lifecycle/update_all"
require_relative "lifecycle/export"
require_relative "lifecycle/test_helpers"
