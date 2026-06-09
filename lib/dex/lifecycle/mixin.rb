# frozen_string_literal: true

module Dex
  class Lifecycle
    module Mixin
      def self.build(lifecycle_class)
        Module.new do
          singleton_class.define_method(:included) do |base|
            Mixin.install(base, lifecycle_class)
          end
        end
      end

      def self.install(model, lifecycle_class)
        existing = installed_lifecycle(model)
        if existing
          return if existing.equal?(lifecycle_class)

          raise ArgumentError,
            "#{model.name} already has lifecycle #{existing.name || "Lifecycle"} installed. " \
              "A model has exactly one lifecycle; remove one of the includes."
        end

        lifecycle_class.finalize!

        declared = lifecycle_class.model_class
        unless model <= declared
          raise ArgumentError,
            "#{lifecycle_class.name || "Lifecycle"} declares `model #{declared.name}`, but its " \
              "mixin was included into #{model.name}. Include the mixin into #{declared.name} " \
              "(or a subclass of it), or fix the model declaration."
        end

        if model.method_defined?(:lifecycle) || model.private_method_defined?(:lifecycle)
          raise ArgumentError,
            "#{model.name} already defines #lifecycle, which Dex::Lifecycle needs for its " \
              "accessor. Rename the existing method."
        end

        # Detect and cache the backend on the lifecycle class (shared per lifecycle).
        backend = Backend.detect(model)
        lifecycle_class.instance_variable_set(:@_dex_lifecycle_backend, backend)

        model.instance_variable_set(:@_dex_lifecycle_class, lifecycle_class)
        def model.dex_lifecycle_class
          Dex::Lifecycle::Mixin.installed_lifecycle(self)
        end

        state_column = lifecycle_class.state_column
        history_column = lifecycle_class.history_column
        initial_state = lifecycle_class.initial_state

        backend.install_state_field(model, state_column, initial_state)
        backend.install_history_field(model, history_column) if history_column

        _install_validations(model, state_column, lifecycle_class)
        _install_accessor(model, lifecycle_class)
        _install_scopes(model, lifecycle_class, backend)
        _install_flush_hooks(model, backend)
        _install_seed_hook(model, lifecycle_class)
      end

      # The lifecycle installed on a model class, walking up the ancestry so
      # STI subclasses resolve their parent's lifecycle.
      def self.installed_lifecycle(model)
        klass = model
        while klass
          if klass.instance_variable_defined?(:@_dex_lifecycle_class)
            return klass.instance_variable_get(:@_dex_lifecycle_class)
          end
          klass = klass.superclass
        end
        nil
      end

      def self._install_validations(model, state_column, lifecycle_class)
        state_names = lifecycle_class.states.map(&:to_s)
        lc_name = lifecycle_class.name || "Lifecycle"
        model.validates state_column, inclusion: {
          in: state_names,
          message: "is not a valid state (%{value}). Valid states for #{lc_name}: #{state_names.join(", ")}"
        }
      end

      def self._install_accessor(model, lifecycle_class)
        model.define_method(:lifecycle) do
          @_dex_lifecycle_accessor ||= Accessor.new(record: self, lifecycle_class: lifecycle_class)
        end

        model.define_method(:_dex_lifecycle_reset_accessor!) do
          return unless instance_variable_defined?(:@_dex_lifecycle_accessor)

          accessor = @_dex_lifecycle_accessor
          accessor&._clear!
        end
        model.send(:private, :_dex_lifecycle_reset_accessor!)

        # Override reload to also reset the accessor
        reload_module = Module.new do
          def reload(*)
            super.tap { send(:_dex_lifecycle_reset_accessor!) }
          end
        end
        model.prepend(reload_module)
      end

      def self._install_scopes(model, lifecycle_class, backend)
        state_col = lifecycle_class.state_column
        history_col = lifecycle_class.history_column

        if defined?(::ActiveRecord::Base) && model < ::ActiveRecord::Base
          model.scope :in_state, ->(*states) { where(state_col => states.map(&:to_s)) }
          model.scope :not_in_state, ->(*states) { where.not(state_col => states.map(&:to_s)) }
          if history_col
            model.define_singleton_method(:history_contains) do |**conditions|
              backend.history_contains_fragment(all, history_col, conditions)
            end
          end
        elsif defined?(::Mongoid::Document) && model.include?(::Mongoid::Document)
          model.scope :in_state, ->(*states) { where(state_col => { "$in" => states.map(&:to_s) }) }
          model.scope :not_in_state, ->(*states) { where(state_col => { "$nin" => states.map(&:to_s) }) }
          if history_col
            model.define_singleton_method(:history_contains) do |**conditions|
              backend.history_contains_fragment(all, history_col, conditions)
            end
          end
        end
      end

      def self._install_flush_hooks(model, backend)
        model.define_method(:_dex_lifecycle_flush_staged) do
          if instance_variable_defined?(:@_dex_lifecycle_accessor) && @_dex_lifecycle_accessor
            @_dex_lifecycle_accessor._flush!
          end
        end
        model.send(:private, :_dex_lifecycle_flush_staged)

        if defined?(::ActiveRecord::Base) && model < ::ActiveRecord::Base
          model.define_method(:_dex_lifecycle_clear_staged) do
            if instance_variable_defined?(:@_dex_lifecycle_accessor) && @_dex_lifecycle_accessor
              @_dex_lifecycle_accessor._clear!
            end
          end
          model.send(:private, :_dex_lifecycle_clear_staged)
        end

        if defined?(::Mongoid::Document) && model.include?(::Mongoid::Document)
          model.define_method(:_dex_lifecycle_clear_staged_around) do |&blk|
            blk.call
          rescue
            if instance_variable_defined?(:@_dex_lifecycle_accessor) && @_dex_lifecycle_accessor
              @_dex_lifecycle_accessor._clear!
            end
            raise
          end
          model.send(:private, :_dex_lifecycle_clear_staged_around)
        end

        backend.install_flush_hooks(model)
      end

      def self._install_seed_hook(model, lifecycle_class)
        return unless lifecycle_class.history_column
        return unless lifecycle_class.history_seed_initial?

        history_col = lifecycle_class.history_column
        state_col = lifecycle_class.state_column

        # Hook before_create so the seed entry rides the INSERT, not a follow-up UPDATE.
        model.define_method(:_dex_lifecycle_seed_initial_entry) do
          current = read_attribute(history_col) || []
          return unless current.empty?

          write_attribute(history_col, [History.entry(state: read_attribute(state_col))])
        end
        model.send(:private, :_dex_lifecycle_seed_initial_entry)

        model.before_create :_dex_lifecycle_seed_initial_entry
      end
    end
  end
end
