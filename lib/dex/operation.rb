# frozen_string_literal: true

# Flow-control primitives (loaded first — layers reference Halt/HaltInterceptor)
require_relative "operation/halt"
require_relative "operation/result_coder"

# Layer classes (loaded before class body so `use` can find them)
require_relative "layer"
require_relative "execution"
require_relative "layer/trace"
require_relative "layer/result"
require_relative "layer/guard"
require_relative "layer/once"
require_relative "layer/lock"
require_relative "layer/record"
require_relative "layer/transaction"
require_relative "layer/rescue"
require_relative "layer/callback"

# Async/Safe stay as simple includes — they're proxy factories, not pipeline participants
require_relative "operation/async_wrapper"
require_relative "operation/safe_wrapper"

module Dex
  class Operation
    RESERVED_PROP_NAMES = %i[call perform async safe once initialize].to_set.freeze

    include Executable
    include PropsSetup
    include TypeCoercion
    include ContextSetup

    extend Registry

    class << self
      def contract
        Contract.new(
          params: _contract_params,
          success: _success_type,
          errors: _declared_errors,
          guards: _contract_guards,
          source_class: self
        )
      end

      def export(format: :hash, **options)
        unless %i[hash json_schema].include?(format)
          raise ArgumentError, "unknown format: #{format.inspect}. Known: :hash, :json_schema"
        end

        sorted = registry.sort_by(&:name)
        sorted.map do |klass|
          case format
          when :hash then klass.contract.to_h
          when :json_schema then klass.contract.to_json_schema(**options)
          end
        end
      end

      private

      def _contract_params
        return {} unless respond_to?(:literal_properties)

        literal_properties.each_with_object({}) do |prop, hash|
          hash[prop.name] = prop.type
        end
      end

      def _contract_guards
        return [] unless respond_to?(:_guard_list)

        _guard_list.map do |g|
          { name: g.name, message: g.message, requires: g.requires }
        end
      end
    end

    def perform(*, **)
    end

    def self.method_added(method_name)
      super
      return unless method_name == :perform

      private :perform
    end

    private :perform

    def self.call(**kwargs)
      new(**kwargs).call
    end

    include AsyncWrapper
    include SafeWrapper

    use Layer::Trace, at: :outer
    use Layer::Result
    use Layer::Guard
    use Layer::Once
    use Layer::Lock
    use Layer::Record
    use Layer::Transaction
    use Layer::Rescue
    use Layer::Callback
  end
end

# Nested classes (reopen Operation after it's defined)
require_relative "operation/outcome"
require_relative "operation/async_proxy"
require_relative "operation/record_backend"
require_relative "operation/transaction_adapter"
require_relative "operation/jobs"
require_relative "operation/ticket"
require_relative "operation/explain"
require_relative "operation/export"
require_relative "operation/contract"

Dex::Operation.extend(Dex::Operation::Explain)

# Top-level aliases (depend on Operation::Ok/Err)
require_relative "match"

# Make Ok/Err available without prefix inside operations
Dex::Operation.include(Dex::Match)
