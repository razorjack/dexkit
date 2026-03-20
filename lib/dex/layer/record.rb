# frozen_string_literal: true

module Dex
  class Layer
    class Record < Layer
      module DSL
        def record(enabled = nil, **options)
          validate_options!(options, %i[params result], :record)

          if enabled == false
            set :record, enabled: false
          elsif enabled == true || enabled.nil?
            merged = { enabled: true, params: true, result: true }.merge(options)
            set :record, **merged
          else
            raise ArgumentError,
              "record expects true, false, or nil, got: #{enabled.inspect}"
          end
        end

        def _record_required_fields(async: false)
          settings = settings_for(:record)
          fields = %w[name status performed_at error_code error_message error_details]
          fields << "params" if async || settings.fetch(:params, true)
          fields << "result" if settings.fetch(:result, true)
          fields
        end
      end

      def call(ctx, &next_step)
        validate_backend!(ctx) if enabled?(ctx) || ctx.record_id
        interceptor = Operation::HaltInterceptor.new { next_step.call }

        if ctx.record_id
          update_outcome!(ctx, interceptor)
        elsif enabled?(ctx)
          save!(ctx, interceptor)
        end

        interceptor.rethrow!
        interceptor.result
      rescue => e
        record_failure!(ctx, e) if ctx.record_id || enabled?(ctx)
        raise
      end

      private

      def enabled?(ctx)
        return false unless Dex.record_backend
        return false unless ctx.operation.class.name

        record_settings = ctx.operation.class.settings_for(:record)
        record_settings.fetch(:enabled, true)
      end

      def validate_backend!(ctx, async: false)
        Dex.record_backend.ensure_fields!(
          ctx.operation.class.send(:_record_required_fields, async: async),
          feature: async ? "async recording" : "operation recording"
        )
      end

      def save!(ctx, interceptor)
        attrs = base_attrs(ctx)
        if interceptor.error?
          attrs.merge!(error_attrs(code: interceptor.halt.error_code,
            message: interceptor.halt.error_message,
            details: interceptor.halt.error_details))
        else
          attrs.merge!(success_attrs(ctx, interceptor.result))
        end
        Dex.record_backend.create_record(attrs)
      rescue => e
        handle_error(e)
      end

      def update_outcome!(ctx, interceptor)
        attrs = if interceptor.error?
          error_attrs(code: interceptor.halt.error_code,
            message: interceptor.halt.error_message,
            details: interceptor.halt.error_details)
        else
          success_attrs(ctx, interceptor.result)
        end
        Dex.record_backend.update_record(ctx.record_id, base_attrs(ctx, include_id: false).merge(attrs))
      rescue => e
        handle_error(e)
      end

      def record_failure!(ctx, exception)
        attrs = if exception.is_a?(Dex::Error)
          error_attrs(code: exception.code, message: exception.message, details: exception.details)
        else
          {
            status: "failed",
            error_code: exception.class.name,
            error_message: exception.message,
            performed_at: current_time
          }
        end

        if ctx.operation.instance_variable_defined?(:@_once_key) ||
            ctx.operation.class.settings_for(:once).fetch(:defined, false)
          attrs[:once_key] = nil
        end

        if ctx.record_id
          Dex.record_backend.update_record(ctx.record_id, base_attrs(ctx, include_id: false).merge(attrs))
        else
          Dex.record_backend.create_record(base_attrs(ctx).merge(attrs))
        end
      rescue => e
        handle_error(e)
      end

      def base_attrs(ctx, include_id: true)
        trace_snapshot = Dex::Trace.current
        actor_frame = Dex::Trace.actor

        attrs = {
          name: ctx.operation.class.name,
          trace_id: Dex::Trace.trace_id,
          trace: trace_snapshot.map(&:to_h),
          actor_type: actor_frame&.actor_type,
          actor_id: actor_frame&.id&.to_s
        }
        attrs[:id] = ctx.id if include_id
        attrs[:params] = params?(ctx) ? params(ctx) : nil
        attrs
      end

      def success_attrs(ctx, result)
        attrs = { status: "completed", performed_at: current_time }
        attrs[:result] = Operation::ResultCoder.encode(result, ctx.operation.class) if result?(ctx)
        attrs
      end

      def error_attrs(code:, message:, details:)
        {
          status: "error",
          error_code: code.to_s,
          error_message: message || code.to_s,
          error_details: Operation::ResultCoder.sanitize(details),
          performed_at: current_time
        }
      end

      def params(ctx)
        ctx.operation.send(:_props_as_json)
      end

      def params?(ctx)
        ctx.operation.class.settings_for(:record).fetch(:params, true)
      end

      def result?(ctx)
        ctx.operation.class.settings_for(:record).fetch(:result, true)
      end

      def current_time
        Time.respond_to?(:current) ? Time.current : Time.now
      end

      def handle_error(error)
        Dex.warn("Failed to record operation: #{error.message}")
      end
    end
  end
end
