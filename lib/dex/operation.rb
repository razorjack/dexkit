# frozen_string_literal: true

require_relative "operation/result_coder"

# Layer classes (loaded before class body so `use` can find them)
require_relative "layer"
require_relative "execution"
require_relative "layer/trace"
require_relative "layer/result"
require_relative "layer/guard"
require_relative "layer/transaction"
require_relative "layer/rescue"
require_relative "layer/callback"

# Async stays as a simple include — it's a proxy factory, not a pipeline participant
require_relative "operation/async_wrapper"

module Dex
  class Operation
    RESERVED_PROP_NAMES = %i[
      call call! perform async meta initialize props_to_h after_commit
      principal actor
    ].to_set.freeze

    # Opts into _Ref(lock: true) props. Row locks are acquired when the
    # operation's transaction opens (see Layer::Transaction). Only Operation
    # has a transaction pipeline, so only Operation supports locked refs.
    SUPPORTS_LOCKED_REFS = true

    # Opts into _Ref(scope: :authorized) props and resolver-based ref
    # coercion. Scoped resolution runs through the authorization evaluator,
    # which only Operation has.
    SUPPORTS_SCOPED_REFS = true

    include Executable
    include PropsSetup
    include TypeCoercion
    include ContextSetup
    include Dex::Authorize::InstanceMethods

    extend Registry
    extend Dex::Authorize::DSL
    extend Dex::Annotate

    class << self
      def contract
        Contract.new(
          params: _contract_params,
          success: Layer::Result.success_type(self),
          errors: Layer::Result.declared_errors(self),
          guards: _contract_guards,
          error_definitions: Layer::Result.error_definitions(self),
          authorization: authorization,
          annotations: annotations,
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
        return [] unless respond_to?(:guard)

        Layer::Guard.definitions(self).map do |g|
          { name: g.name, message: g.message, requires: g.requires }
        end
      end
    end

    def perform(*, **)
    end

    # On whose authority this operation runs — the innermost identity
    # installed via Dex.with_actor. principal is the live object; actor is
    # its canonical frozen descriptor. Both nil without an identity.
    def principal
      Dex.principal
    end
    private :principal

    def actor
      Dex.actor
    end
    private :actor

    def self.method_added(method_name)
      super
      return unless method_name == :perform

      private :perform
    end

    private :perform

    def self.call(**kwargs)
      new(**kwargs).call
    end

    def self.call!(**kwargs)
      new(**kwargs).call!
    end

    # call_serialized is provided by Dex::TypeCoercion::ClassMethods.

    include AsyncWrapper
    include Match

    use Layer::Trace, at: :outer
    use Layer::Result
    use Layer::Guard
    use Layer::Transaction
    use Layer::Rescue
    use Layer::Callback
  end
end

# Nested classes (reopen Operation after it's defined)
require_relative "operation/async_proxy"
require_relative "operation/transaction_adapter"
require_relative "operation/jobs"
require_relative "operation/ticket"
require_relative "operation/explain"
require_relative "operation/export"
require_relative "operation/contract"

Dex::Operation.extend(Dex::Operation::Explain)
