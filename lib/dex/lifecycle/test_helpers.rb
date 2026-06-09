# frozen_string_literal: true

module Dex
  class Lifecycle
    module TestHelpers
      def assert_transition(record, transition_name, to: nil)
        previous_state = record.read_attribute(record.lifecycle.lifecycle_class.state_column)
        new_state = record.lifecycle.public_send("#{transition_name}!")
        if to
          expected = to.to_s
          assert_equal expected, new_state, "expected transition :#{transition_name} to land on #{expected.inspect}"
        end
        new_state
      rescue Dex::Error => e
        flunk "expected transition :#{transition_name} from #{previous_state.inspect} to succeed, but got: #{e.message}"
      end

      def assert_transition_fails(record, transition_name, code: nil)
        accessor = record.lifecycle
        result = accessor.public_send(transition_name)
        assert result.error?, "expected transition :#{transition_name} to fail, but it succeeded"
        if code
          assert_equal code, result.error.code,
            "expected transition :#{transition_name} to fail with code #{code.inspect}, got #{result.error.code.inspect}"
        end
        result.error
      end

      def assert_can_transition(record, transition_name)
        accessor = record.lifecycle
        assert accessor.can?(transition_name),
          "expected #{record.class.name} to be able to :#{transition_name} from #{accessor.send(:_current_state).inspect}"
      end

      def refute_can_transition(record, transition_name)
        accessor = record.lifecycle
        refute accessor.can?(transition_name),
          "expected #{record.class.name} to NOT be able to :#{transition_name} from #{accessor.send(:_current_state).inspect}"
      end

      def assert_in_state(record, *states)
        accessor = record.lifecycle
        assert accessor.in_state?(*states),
          "expected #{record.class.name} to be in #{states.inspect}, was #{accessor.send(:_current_state).inspect}"
      end

      def assert_history_includes(record, **conditions)
        unknown = conditions.keys - %i[state via meta]
        if unknown.any?
          raise ArgumentError,
            "assert_history_includes: unknown key #{unknown.first.inspect}. Allowed: :state, :via, :meta"
        end

        history = record.lifecycle.history
        found = history.any? do |entry|
          conditions.all? do |key, value|
            case key
            when :state then entry.state == value.to_s
            when :via then entry.via == value.to_s
            when :meta
              meta = entry.meta || {}
              value.all? { |k, v| meta[k.to_s] == v }
            end
          end
        end
        assert found, "expected history to include entry matching #{conditions.inspect}, got #{history.map(&:to_h).inspect}"
      end

      def assert_staged(record, *transitions)
        accessor = record.lifecycle
        if transitions.empty?
          assert accessor.staged?, "expected at least one staged transition on #{record.class.name}"
        else
          actual = accessor.staged_transitions
          if transitions.size == 1
            assert actual.include?(transitions.first),
              "expected :#{transitions.first} to be staged, got #{actual.inspect}"
          else
            assert_equal transitions, actual,
              "expected staged transitions #{transitions.inspect}, got #{actual.inspect}"
          end
        end
      end

      def refute_staged(record)
        accessor = record.lifecycle
        refute accessor.staged?, "expected no staged transitions, got #{accessor.staged_transitions.inspect}"
      end
    end
  end
end
