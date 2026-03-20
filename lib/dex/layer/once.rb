# frozen_string_literal: true

module Dex
  class Layer
    class Once < Layer
      module DSL
        def once(*props, expires_in: nil, &block)
          if settings_for(:once)[:defined]
            raise ArgumentError, "once can only be declared once per operation"
          end

          record_settings = settings_for(:record)
          if record_settings[:enabled] == false
            raise ArgumentError, "once requires record to be enabled"
          end

          if record_settings[:result] == false
            raise ArgumentError, "once requires result recording (cannot use record result: false)"
          end

          if block && props.any?
            raise ArgumentError, "once accepts either prop names or a block, not both"
          end

          if expires_in && !expires_in.is_a?(Numeric)
            raise ArgumentError, "once :expires_in must be a duration, got: #{expires_in.inspect}"
          end

          _once_validate_props!(props) if props.any?

          set(:once,
            defined: true,
            props: props.any? ? props : nil,
            block: block || nil,
            expires_in: expires_in)
        end

        def clear_once!(key = nil, **props)
          derived = if key.is_a?(String)
            key
          elsif props.any?
            _once_build_scoped_key(props)
          else
            raise ArgumentError, "pass a String key or keyword arguments matching the once props"
          end
          _once_validate_backend!
          Dex.record_backend.update_record_by_once_key(derived, once_key: nil)
        end

        def _once_build_scoped_key(props_hash)
          segments = props_hash.sort_by { |k, _| k.to_s }.map do |k, v|
            "#{k}=#{URI.encode_www_form_component(v.to_s)}"
          end
          "#{name}/#{segments.join("/")}"
        end

        private

        def _once_required_fields
          fields =
            if respond_to?(:_record_required_fields, true)
              send(:_record_required_fields)
            else
              []
            end

          fields << "once_key"
          fields << "once_key_expires_at" if settings_for(:once)[:expires_in]
          fields.uniq
        end

        def _once_validate_backend!
          unless Dex.record_backend
            raise "once requires a record backend (configure Dex.record_class)"
          end

          Dex.record_backend.ensure_fields!(_once_required_fields, feature: "once")
        end

        def _once_validate_props!(prop_names)
          return unless respond_to?(:literal_properties)

          defined_names = literal_properties.map(&:name).to_set
          unknown = prop_names.reject { |p| defined_names.include?(p) }
          return if unknown.empty?

          raise ArgumentError,
            "once references unknown prop(s): #{unknown.map(&:inspect).join(", ")}. " \
            "Defined: #{defined_names.map(&:inspect).join(", ")}"
        end
      end

      module InstanceMethods
        def once(key)
          @_once_key = key
          @_once_key_explicit = true
          self
        end
      end

      def call(ctx, &next_step)
        return next_step.call unless active?(ctx)

        key = derive_key(ctx)
        return next_step.call if key.nil? && explicit?(ctx)

        ensure_backend!(ctx)

        raise "once key must not be nil" if key.nil?

        expires_in = ctx.operation.class.settings_for(:once)[:expires_in]
        expires_at = expires_in ? current_time + expires_in : nil

        existing = Dex.record_backend.find_by_once_key(key)
        if existing
          finalize_duplicate!(ctx, existing)
          return replay!(ctx, existing)
        end

        expired = Dex.record_backend.find_expired_once_key(key)
        Dex.record_backend.update_record(expired.id.to_s, once_key: nil) if expired

        claim!(ctx, key, expires_at) { next_step.call }
      end

      # Public — used by Explain for key introspection
      def derive_key(ctx)
        return ctx.operation.instance_variable_get(:@_once_key) if explicit?(ctx)

        settings = ctx.operation.class.settings_for(:once)

        if settings[:block]
          ctx.operation.instance_exec(&settings[:block])
        elsif settings[:props]
          props_hash = settings[:props].each_with_object({}) { |p, h| h[p] = ctx.operation.public_send(p) }
          ctx.operation.class._once_build_scoped_key(props_hash)
        else
          hash = {}
          if ctx.operation.class.respond_to?(:literal_properties)
            ctx.operation.class.literal_properties.each { |p| hash[p.name] = ctx.operation.public_send(p.name) }
          end
          ctx.operation.class._once_build_scoped_key(hash)
        end
      end

      private

      def explicit?(ctx)
        ctx.operation.instance_variable_defined?(:@_once_key_explicit) &&
          ctx.operation.instance_variable_get(:@_once_key_explicit)
      end

      def active?(ctx)
        return true if explicit?(ctx)

        ctx.operation.class.settings_for(:once).fetch(:defined, false)
      end

      def ensure_backend!(ctx)
        ctx.operation.class.send(:_once_validate_backend!)
      end

      def claim!(ctx, key, expires_at)
        begin
          acquire_key!(ctx, key, expires_at)
        rescue => e
          if Dex.record_backend.unique_constraint_error?(e)
            existing = Dex.record_backend.find_by_once_key(key)
            if existing
              finalize_duplicate!(ctx, existing)
              return replay!(ctx, existing)
            end

            raise "once key #{key.inspect} is claimed by another in-flight execution"
          end
          raise
        end
        yield
      end

      def acquire_key!(ctx, key, expires_at)
        if ctx.record_id
          Dex.record_backend.update_record(ctx.record_id,
            once_key: key, once_key_expires_at: expires_at)
        else
          record = Dex.record_backend.create_record(
            id: ctx.id,
            name: ctx.operation.class.name,
            once_key: key,
            once_key_expires_at: expires_at,
            status: "pending"
          )
          ctx.record_id = record.id.to_s
        end
      end

      def finalize_duplicate!(ctx, source_record)
        return unless ctx.record_id

        attrs = { performed_at: current_time }
        if source_record.status == "error"
          attrs[:status] = "error"
          attrs[:error_code] = source_record.error_code
          attrs[:error_message] = source_record.error_message
          attrs[:error_details] = source_record.respond_to?(:error_details) ? source_record.error_details : nil
        else
          attrs[:status] = "completed"
          attrs[:result] = source_record.respond_to?(:result) ? source_record.result : nil
        end
        Dex.record_backend.update_record(ctx.record_id, attrs)
      rescue => e
        Dex.warn("Failed to finalize replayed record: #{e.message}")
      end

      def replay!(ctx, record)
        case record.status
        when "completed"
          replay_success(ctx, record)
        when "error"
          replay_error(record)
        end
      end

      def replay_success(ctx, record)
        stored = record.respond_to?(:result) ? record.result : nil
        Operation::ResultCoder.decode(stored, ctx.operation.class)
      end

      def replay_error(record)
        raise Dex::Error.new(
          record.error_code.to_sym,
          record.error_message,
          details: record.respond_to?(:error_details) ? record.error_details : nil
        )
      end

      def current_time
        Time.respond_to?(:current) ? Time.current : Time.now
      end
    end
  end
end
