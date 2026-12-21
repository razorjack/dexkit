# frozen_string_literal: true

require_relative "../test_subject"

module Dex
  class Func
    module TestHelpers
      extend Dex::Concern

      module ClassMethods
        include Dex::TestSubject

        def _dex_test_subject_bases = super | [Dex::Func]
      end

      def call_func(*args, **params)
        klass = _dex_resolve_func_subject(args)
        klass.new(**params).call
      end

      def call_func!(*args, **params)
        klass = _dex_resolve_func_subject(args)
        klass.new(**params).call!
      end

      private

      def _dex_resolve_func_subject(args)
        if args.first.is_a?(Class) && args.first < Dex::Func
          args.first
        elsif (subject = self.class._dex_test_subject(Dex::Func))
          subject
        else
          raise ArgumentError,
            "No func class specified. Pass it as the first argument or use `testing MyFunc` in your test class."
        end
      end
    end
  end
end
