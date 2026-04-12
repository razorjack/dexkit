# frozen_string_literal: true

module Dex
  module Executable
    def self.included(base)
      base.include(Dex::Settings)
      base.extend(ClassMethods)
    end

    module ClassMethods
      def inherited(subclass)
        subclass.instance_variable_set(:@_pipeline, pipeline.dup)
        super
      end

      def pipeline
        @_pipeline ||= Pipeline.new
      end

      def use(layer_class, as: nil, before: nil, after: nil, at: nil)
        unless layer_class.is_a?(Class) && layer_class <= Dex::Layer
          raise ArgumentError,
            "use expects a Dex::Layer subclass, got: #{layer_class.inspect}. " \
            "Wrapper modules are no longer supported — see Dex::Layer for the new pattern."
        end
        layer_name = as || _derive_layer_name(layer_class)
        pipeline.add(layer_name, layer: layer_class, before: before, after: after, at: at)
        extend(layer_class::DSL) if defined?(layer_class::DSL)
        include(layer_class::InstanceMethods) if defined?(layer_class::InstanceMethods)
      end

      private

      def _derive_layer_name(layer_class)
        base = layer_class.name&.split("::")&.last
        raise ArgumentError, "anonymous layer classes require explicit as: parameter" unless base

        base.sub(/Layer\z/, "")
          .gsub(/([a-z])([A-Z])/, '\1_\2')
          .downcase
          .to_sym
      end
    end

    def meta(**values)
      @_dex_meta ||= {}
      @_dex_meta.merge!(values)
      self
    end

    def call
      result = call!
      Dex::Ok.new(result, source: self.class)
    rescue Dex::Error => e
      Dex::Err.new(e, source: self.class)
    end

    def call!
      execution_id = defined?(@_dex_execution_id) ? @_dex_execution_id : nil
      meta = defined?(@_dex_meta) ? @_dex_meta : nil
      ticketed = defined?(@_dex_ticketed) && @_dex_ticketed
      ctx = Execution.new(self, id: execution_id, id_prefix: _id_prefix, meta: meta, ticketed: ticketed)
      self.class.pipeline.execute(ctx) { perform }
    ensure
      @_dex_execution_id = ctx&.id
      @_dex_trace_id = ctx&.trace_id
      @_dex_ticketed = false
      @_dex_meta = nil
    end

    private

    def _id_prefix = "op_"
  end
end
