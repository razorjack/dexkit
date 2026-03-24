# frozen_string_literal: true

module Dex
  class Operation
    module Explain
      def explain(**kwargs)
        Explain.build(self, **kwargs)
      end

      class << self
        def build(klass, **kwargs) # rubocop:disable Metrics/MethodLength
          error = nil
          instance = begin
            klass.new(**kwargs)
          rescue Literal::TypeError, ArgumentError => e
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
          info[:lock] = active.include?(:lock) ? lock(klass, ctx) : { active: false }
          info[:transaction] = active.include?(:transaction) ? transaction(klass) : { enabled: false }
          info[:rescue_from] = active.include?(:rescue) ? rescue_info(klass) : {}
          info[:callbacks] = active.include?(:callback) ? callbacks(klass) : { before: 0, after: 0, around: 0 }

          custom_layers(klass, ctx, active, info)

          info[:pipeline] = klass.pipeline.layers.map(&:name)
          info[:callable] = instance ? callable?(info) : false
          info.freeze
        end

        private

        def callable?(info) = info[:guards][:passed]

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

          layer = Layer::Guard.new
          explain_data = layer.explain(ctx)
          explain_data || { passed: true, results: [] }
        end

        def lock(klass, ctx) # rubocop:disable Metrics/MethodLength
          settings = klass.settings_for(:advisory_lock)
          return { active: false } unless settings.fetch(:enabled, false)

          key = if ctx
            begin
              Layer::Lock.new.resolve_key(ctx)
            rescue ArgumentError, NoMethodError
              nil
            end
          else
            case settings[:key]
            when String then settings[:key]
            when nil then klass.name
            end
          end

          { active: true, key: key, timeout: settings[:timeout] }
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

        def custom_layers(klass, ctx, active, info)
          return unless ctx

          klass.pipeline.layers.each do |entry|
            next if %i[trace result guard lock transaction rescue callback].include?(entry.name)

            layer = entry.layer.new
            layer_info = layer.explain(ctx)
            info[entry.name] = layer_info if layer_info
          end
        end
      end
    end
  end
end
