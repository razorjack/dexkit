# frozen_string_literal: true

module Dex
  class Lifecycle
    class StageProxy
      def initialize(accessor)
        @accessor = accessor
      end

      def method_missing(name, *args, **kwargs, &block)
        transition_name, kind = _parse(name)
        return super unless transition_name

        case kind
        when :bang
          Runner.execute(
            lifecycle_class: @accessor.lifecycle_class,
            record: @accessor.record,
            transition_name: transition_name,
            meta: kwargs[:meta] || {},
            stage: true
          )
        when :safe
          begin
            value = Runner.execute(
              lifecycle_class: @accessor.lifecycle_class,
              record: @accessor.record,
              transition_name: transition_name,
              meta: kwargs[:meta] || {},
              stage: true
            )
            Dex::Ok.new(value, source: @accessor.lifecycle_class)
          rescue Dex::Error => e
            Dex::Err.new(e, source: @accessor.lifecycle_class)
          end
        end
      end

      def respond_to_missing?(name, include_private = false)
        transition_name, = _parse(name)
        return true if transition_name

        super
      end

      private

      def _parse(name)
        s = name.to_s
        if s.end_with?("!")
          base = s.chomp("!").to_sym
          return [base, :bang] if @accessor.lifecycle_class.find_transition(base)
        else
          base = s.to_sym
          return [base, :safe] if @accessor.lifecycle_class.find_transition(base)
        end
        [nil, nil]
      end
    end
  end
end
