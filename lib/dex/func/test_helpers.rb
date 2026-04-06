# frozen_string_literal: true

module Dex
  class Func
    module TestHelpers
      extend Dex::Concern

      module ClassMethods
        def testing(klass)
          @_dex_func_test_subject = klass
        end

        def _dex_func_test_subject
          return @_dex_func_test_subject if defined?(@_dex_func_test_subject) && @_dex_func_test_subject

          superclass._dex_func_test_subject if superclass.respond_to?(:_dex_func_test_subject)
        end
      end

      def call_func(*args, **params)
        klass = _dex_resolve_func_subject(args)
        klass.new(**params).safe.call
      end

      def call_func!(*args, **params)
        klass = _dex_resolve_func_subject(args)
        klass.new(**params).call
      end

      private

      def _dex_resolve_func_subject(args)
        if args.first.is_a?(Class) && args.first < Dex::Func
          args.first
        elsif self.class._dex_func_test_subject
          self.class._dex_func_test_subject
        else
          raise ArgumentError,
            "No func class specified. Pass it as the first argument or use `testing MyFunc` in your test class."
        end
      end
    end
  end
end
