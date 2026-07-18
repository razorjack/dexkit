# frozen_string_literal: true

module Dex
  class Operation
    module Explain
      # Layers whose explain output is gathered explicitly under their own
      # keys in build; everything else in the pipeline is a custom layer.
      BUILTIN_LAYERS = [
        Layer::Trace, Layer::Result, Layer::Guard,
        Layer::Transaction, Layer::Rescue, Layer::Callback
      ].freeze

      def explain(**kwargs)
        Explain.build(self, **kwargs)
      end

      class << self
        def build(klass, **kwargs) # rubocop:disable Metrics/MethodLength
          error = nil
          instance = begin
            klass.new(**kwargs)
          rescue Literal::TypeError, ArgumentError, Dex::Authorize::ScopedRefNotFound => e
            error = e
            nil
          end

          ctx = instance ? Execution.new(instance) : nil

          info = {}
          active = klass.pipeline.layers.map(&:name).to_set

          info[:operation] = klass.name || "(anonymous)"
          desc = klass.description
          info[:description] = desc if desc
          info[:error] = "#{error.class}: #{error.message}" if error
          info[:props] = props(klass, instance)
          info[:context] = context_info(klass, instance, kwargs)

          info[:guards] = active.include?(:guard) ? guards(ctx) : { passed: true, results: [] }
          info[:transaction] = active.include?(:transaction) ? transaction(klass) : { enabled: false }
          info[:rescue_from] = active.include?(:rescue) ? rescue_info(klass) : {}
          info[:callbacks] = active.include?(:callback) ? callbacks(klass) : { before: 0, after: 0, around: 0 }

          custom_layers(klass, ctx, info)

          info[:pipeline] = klass.pipeline.layers.map(&:name)
          info[:authorization] = authorization_info(klass, instance)
          info[:callable] = instance ? callable?(info) : false
          info[:executable] = info[:authorization][:stance] != :undeclared &&
            info[:authorization][:authorized] && info[:callable]
          info.freeze
        end

        private

        def callable?(info) = info[:guards][:passed]

        # Stance, declarations (including block names), per-check results,
        # and the preflight answer — sharing the one instance explain
        # already built, so scoped lookups and policy calls run once.
        def authorization_info(klass, instance)
          stance = klass.respond_to?(:authorization) ? klass.authorization : :undeclared

          declarations = if klass.respond_to?(:_authorize_declarations)
            klass._authorize_declarations.map do |declaration|
              { kind: declaration.kind, prop: declaration.prop, action: declaration.action,
                subject: declaration.subject, name: declaration.name }.compact
            end
          else
            []
          end

          checks = if instance && stance == :protected
            Dex::Authorize::Evaluator.check_results(instance).map do |result|
              declaration = result[:declaration]
              { kind: declaration.kind, prop: declaration.prop, name: declaration.name,
                allowed: result[:allowed] }.compact
            end
          else
            []
          end

          authorized = case stance
          when :undeclared then false
          when :open then true
          else instance ? checks.all? { |check| check[:allowed] } : false
          end

          { stance: stance, declarations: declarations, checks: checks, authorized: authorized }
        end

        def props(klass, instance)
          return {} unless klass.respond_to?(:literal_properties)
          return {} unless instance

          klass.literal_properties.each_with_object({}) do |prop, hash|
            hash[prop.name] = instance.public_send(prop.name)
          end
        end

        def context_info(klass, instance, explicit_kwargs) # rubocop:disable Metrics/MethodLength
          mappings = klass.respond_to?(:context_mappings) ? klass.context_mappings : {}
          return { resolved: {}, mappings: {}, source: {} } if mappings.empty?

          ambient = Dex.context
          resolved = {}
          source = {}

          mappings.each do |prop_name, context_key|
            resolved[prop_name] = instance.public_send(prop_name) if instance
            source[prop_name] = if explicit_kwargs.key?(prop_name)
              :explicit
            elsif ambient.key?(context_key)
              :ambient
            elsif instance || prop_has_default?(klass, prop_name)
              :default
            else
              :missing
            end
          end

          { resolved: resolved, mappings: mappings, source: source }
        end

        def guards(ctx)
          return { passed: false, results: [] } unless ctx

          Layer::Guard.new.explain(ctx)
        end

        def prop_has_default?(klass, prop_name)
          return false unless klass.respond_to?(:literal_properties)

          klass.literal_properties.any? { |p| p.name == prop_name && p.default? }
        end

        def transaction(klass)
          settings = klass.settings_for(:transaction)
          return { enabled: false } unless settings.fetch(:enabled, true)

          adapter_name = settings.fetch(:adapter, Dex.transaction_adapter)
          adapter = Operation::TransactionAdapter.for(adapter_name)
          { enabled: !adapter.nil? }
        end

        def rescue_info(klass)
          Layer::Rescue.handlers(klass).each_with_object({}) do |h, hash|
            hash[h[:exception_class].name] = h[:code]
          end
        end

        def callbacks(klass)
          return { before: 0, after: 0, around: 0 } unless klass.respond_to?(:before)

          {
            before: Layer::Callback.list(klass, :before).size,
            after: Layer::Callback.list(klass, :after).size,
            around: Layer::Callback.list(klass, :around).size
          }
        end

        def custom_layers(klass, ctx, info)
          return unless ctx

          klass.pipeline.layers.each do |entry|
            next if BUILTIN_LAYERS.include?(entry.layer)

            layer_info = entry.layer.new.explain(ctx)
            info[entry.name] = layer_info if layer_info
          end
        end
      end
    end
  end
end
