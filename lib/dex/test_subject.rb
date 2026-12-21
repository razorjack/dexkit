# frozen_string_literal: true

module Dex
  # Backs the `testing` macro shared by the operation, func and webhook
  # test helpers. Subjects are stored per base class, so a test class can
  # include any combination of helpers and set a subject for each.
  module TestSubject
    def testing(klass)
      bases = _dex_test_subject_bases
      base = bases.find { |candidate| klass.is_a?(Class) && klass < candidate }

      unless base
        *names, last = bases.map(&:name)
        expected = names.empty? ? last : "#{names.join(", ")} or #{last}"
        raise ArgumentError, "testing expects a #{expected} subclass, got #{klass.inspect}."
      end

      (@_dex_test_subjects ||= {})[base] = klass
    end

    def _dex_test_subject(base)
      @_dex_test_subjects&.[](base) ||
        (superclass._dex_test_subject(base) if superclass.respond_to?(:_dex_test_subject))
    end

    # Each helper's ClassMethods adds its base class through super.
    def _dex_test_subject_bases
      defined?(super) ? super : []
    end
  end
end
