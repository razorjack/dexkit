# frozen_string_literal: true

module Dex
  class Operation
    module Explain
      def explain(**kwargs)
        error = nil
        instance = begin
          new(**kwargs)
        rescue Literal::TypeError, ArgumentError => e
          error = e
          nil
        end

        ctx = instance ? Execution.new(instance) : nil

        info = {}
        active = pipeline.layers.map(&:name).to_set

        info[:operation] = name || "(anonymous)"
        desc = description
        info[:description] = desc if desc
        info[:error] = "#{error.class}: #{error.message}" if error
        info[:props] = _explain_props(instance)
        info[:context] = _explain_context(instance, kwargs)

        # Layer-provided explain data
        info[:guards] = active.include?(:guard) ? _explain_guards(ctx) : { passed: true, results: [] }
        info[:once] = active.include?(:once) ? _explain_once(ctx) : { active: false }
        info[:lock] = active.include?(:lock) ? _explain_lock(ctx) : { active: false }
        info[:record] = active.include?(:record) ? _explain_record : { enabled: false }
        info[:transaction] = active.include?(:transaction) ? _explain_transaction : { enabled: false }
        info[:rescue_from] = active.include?(:rescue) ? _explain_rescue : {}
        info[:callbacks] = active.include?(:callback) ? _explain_callbacks : { before: 0, after: 0, around: 0 }

        # Custom layers with explain
        if ctx
          pipeline.layers.each do |entry|
            next if %i[trace result guard once lock record transaction rescue callback].include?(entry.name)

            layer = entry.layer.new
            layer_info = layer.explain(ctx)
            info[entry.name] = layer_info if layer_info
          end
        end

        info[:pipeline] = pipeline.layers.map(&:name)
        info[:callable] = instance ? _explain_callable?(info) : false
        info.freeze
      end

      private

      def _explain_callable?(info)
        return false unless info[:guards][:passed]
        return false if info[:record][:enabled] && info[:record][:status] == :misconfigured

        if info[:once][:active]
          return false if ONCE_BLOCKING_STATUSES.include?(info[:once][:status])
        end

        true
      end

      ONCE_BLOCKING_STATUSES = %i[invalid pending misconfigured unavailable].freeze

      def _explain_props(instance)
        return {} unless respond_to?(:literal_properties)
        return {} unless instance

        literal_properties.each_with_object({}) do |prop, hash|
          hash[prop.name] = instance.public_send(prop.name)
        end
      end

      def _explain_context(instance, explicit_kwargs)
        mappings = respond_to?(:context_mappings) ? context_mappings : {}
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
          elsif instance || _explain_prop_has_default?(prop_name)
            :default
          else
            :missing
          end
        end

        { resolved: resolved, mappings: mappings, source: source }
      end

      def _explain_guards(ctx)
        return { passed: false, results: [] } unless ctx

        layer = Layer::Guard.new
        explain_data = layer.explain(ctx)
        explain_data || { passed: true, results: [] }
      end

      def _explain_once(ctx)
        settings = settings_for(:once)
        return { active: false } unless settings.fetch(:defined, false)

        key = if ctx
          Layer::Once.new.derive_key(ctx)
        end
        {
          active: true,
          key: key,
          status: _explain_once_status(key),
          expires_in: settings[:expires_in]
        }
      end

      def _explain_once_status(key)
        return :invalid if key.nil?
        return :misconfigured if name.nil?
        return :misconfigured unless pipeline.layers.any? { |e| e.name == :record }
        return :unavailable unless Dex.record_backend
        return :misconfigured unless Dex.record_backend.missing_fields(send(:_once_required_fields)).empty?

        existing = Dex.record_backend.find_by_once_key(key)
        return :exists if existing

        if Dex.record_backend.has_field?("once_key_expires_at")
          expired = Dex.record_backend.find_expired_once_key(key)
          return :expired if expired
        end

        pending = Dex.record_backend.find_pending_once_key(key)
        return :pending if pending

        :fresh
      end

      def _explain_lock(ctx)
        settings = settings_for(:advisory_lock)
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
          when nil then name
          end
        end

        { active: true, key: key, timeout: settings[:timeout] }
      end

      def _explain_prop_has_default?(prop_name)
        return false unless respond_to?(:literal_properties)

        literal_properties.any? { |p| p.name == prop_name && p.default? }
      end

      def _explain_record
        settings = settings_for(:record)
        enabled = settings.fetch(:enabled, true) && !!Dex.record_backend && !!name
        return { enabled: false } unless enabled

        {
          enabled: true,
          params: settings.fetch(:params, true),
          result: settings.fetch(:result, true)
        }.tap do |entry|
          missing = Dex.record_backend.missing_fields(send(:_record_required_fields))
          if missing.empty?
            entry[:status] = :ready
          else
            entry[:status] = :misconfigured
            entry[:missing_fields] = missing
          end
        end
      end

      def _explain_transaction
        settings = settings_for(:transaction)
        return { enabled: false } unless settings.fetch(:enabled, true)

        adapter_name = settings.fetch(:adapter, Dex.transaction_adapter)
        adapter = Operation::TransactionAdapter.for(adapter_name)
        { enabled: !adapter.nil? }
      end

      def _explain_rescue
        handlers = respond_to?(:_rescue_handlers) ? _rescue_handlers : []
        handlers.each_with_object({}) do |h, hash|
          hash[h[:exception_class].name] = h[:code]
        end
      end

      def _explain_callbacks
        return { before: 0, after: 0, around: 0 } unless respond_to?(:_callback_list)

        {
          before: _callback_list(:before).size,
          after: _callback_list(:after).size,
          around: _callback_list(:around).size
        }
      end
    end
  end
end
