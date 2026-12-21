# frozen_string_literal: true

module Dex
  class Layer
    class Result < Layer
      def self.success_type(klass)
        inherited_value(klass, :@_success_type)
      end

      def self.declared_errors(klass)
        inherited_list(klass, :@_error_definitions).map { |entry| entry[:code] }.uniq
      end

      # Every code the class may produce: `error` declarations, guards and
      # rescue_from handlers. Once any exist, error! and a Dex::Error
      # escaping perform must use one of them.
      def self.allowed_codes(klass)
        (declared_errors(klass) + Rescue.handlers(klass).map { |handler| handler[:code] }).uniq
      end

      # The default message for a code, shared by error! and the catalog:
      # the nearest `error code, "message"` declaration, then the effective
      # guard's message. nil when neither gives one. A subclass guard that
      # replaces an inherited one without a message does not fall back to
      # the replaced guard's text. rescue_from messages are not defaults:
      # they apply only to the exceptions their handler converts.
      def self.error_message(klass, code)
        declared_message(klass, code) || guard_message(klass, code)
      end

      def self.declared_message(klass, code)
        inherited_list(klass, :@_error_definitions)
          .reverse_each
          .find { |entry| entry[:code] == code && entry[:source] == :declared && entry[:message] }
          &.fetch(:message)
      end

      def self.guard_message(klass, code)
        Guard.definitions(klass).find { |guard| guard.name == code }&.message
      end

      # Canonical ordering for a code's sources in the catalog.
      ERROR_SOURCE_ORDER = { declared: 0, guard: 1, rescue: 2 }.freeze

      # Shared registration path for `error` (source :declared) and guard
      # auto-declaration (source :guard).
      def self.register_error(klass, code, message, source:)
        own_list(klass, :@_error_definitions) <<
          { code: code, message: Dex::Deep.frozen_copy(message), source: source }.freeze
      end

      # The complete public error catalog: every code the class can
      # produce, in declaration order, with its static message and the
      # sources it is reachable from (:declared, :guard, :rescue). A
      # declared message wins. Otherwise the effective guard message and
      # the rescue_from messages are the candidates: one distinct message
      # is reported, and conflicting ones flag the code ambiguous.
      def self.error_definitions(klass)
        entries = inherited_list(klass, :@_error_definitions) +
          Rescue.handlers(klass).map do |handler|
            { code: handler[:code], message: handler[:message], source: :rescue }
          end

        entries.group_by { |entry| entry[:code] }.map do |code, group|
          sources = group.map { |entry| entry[:source] }.uniq.sort_by { |s| ERROR_SOURCE_ORDER.fetch(s) }.freeze
          declared = declared_message(klass, code)
          next { code: code, message: declared, sources: sources, ambiguous: false } if declared

          static = group.filter_map { |entry| entry[:message] if entry[:source] == :rescue }
          static.unshift(guard_message(klass, code)) if sources.include?(:guard)
          static = static.compact.uniq
          { code: code, message: (static.size == 1) ? static.first : nil, sources: sources, ambiguous: static.size > 1 }
        end
      end

      module DSL
        def success(type)
          PropsSetup.validate_type!(type, "#{Dex.label(self)} success")
          @_success_type = type
        end

        def error(*codes)
          message = codes.pop if codes.last.is_a?(String)

          if codes.empty?
            raise ArgumentError,
              "#{Dex.label(self)} error requires at least one Symbol code, e.g. `error :not_found` " \
              "or `error :not_found, \"No such order\"`#{" (got only a message)" if message}."
          end

          invalid = codes.reject { |c| c.is_a?(Symbol) }
          if invalid.any?
            raise ArgumentError, "error codes must be Symbols, got: #{invalid.map(&:inspect).join(", ")}"
          end

          if message && codes.size != 1
            raise ArgumentError,
              "error with a message takes exactly one code, got: #{codes.map(&:inspect).join(", ")}. " \
              "Declare messages one code at a time."
          end

          codes.each { |code| Result.register_error(self, code, message, source: :declared) }
        end
      end

      module InstanceMethods
        def error!(code, message = nil, details: nil)
          unless code.is_a?(Symbol)
            raise ArgumentError,
              "#{Dex.label(self.class)} called error! with #{code.inspect} (#{code.class}). " \
              "Error codes must be Symbols, e.g. error!(:not_found)."
          end

          allowed = Result.allowed_codes(self.class)
          if allowed.any? && !allowed.include?(code)
            raise ArgumentError,
              "#{Dex.label(self.class)} called error! with undeclared code #{code.inspect}. " \
              "Declared codes: #{allowed.inspect}. Declare it with `error #{code.inspect}` " \
              "or use a declared code."
          end

          # Fall back to the message declared alongside the code (error :code,
          # "message"), before Dex::Error's own nil -> code.to_s fallback.
          message ||= Result.error_message(self.class, code)

          throw(:_dex_halt, Dex::Halt.new(type: :error, error_code: code, error_message: message,
            error_details: details))
        end

        def success!(value = nil, **attrs)
          if !value.nil? && !attrs.empty?
            raise ArgumentError,
              "#{Dex.label(self.class)} called success! with both a value (#{value.inspect}) " \
              "and keyword attributes (#{attrs.inspect}). Pass one or the other."
          end

          throw(:_dex_halt, Dex::Halt.new(type: :success, value: attrs.empty? ? value : attrs))
        end
      end

      def call(ctx, &next_step)
        interceptor = Dex::HaltInterceptor.new do
          next_step.call
        rescue Dex::Error => e
          validate_escaping_error!(ctx, e)
          raise
        end
        if interceptor.error?
          h = interceptor.halt
          raise Dex::Error.new(h.error_code, h.error_message, details: h.error_details)
        end
        validate_success_type!(ctx, interceptor.result)
        interceptor.result
      end

      private

      # error! checks its code against the allowed codes, but a Dex::Error
      # raised below this layer (a nested call!, a raise in perform) skips
      # that check.
      def validate_escaping_error!(ctx, error)
        klass = ctx.operation.class
        allowed = Result.allowed_codes(klass)
        return if allowed.empty? || allowed.include?(error.code)

        raise ArgumentError,
          "#{Dex.label(klass)} let Dex::Error #{error.code.inspect} escape from perform (a nested " \
          "call! or a raised Dex::Error), but declares only #{allowed.inspect}. Declare it with " \
          "`error #{error.code.inspect}`, or rescue it and call error! with a declared code."
      end

      def validate_success_type!(ctx, value)
        success_type = Result.success_type(ctx.operation.class)
        return unless success_type
        return if success_type === value

        klass = ctx.operation.class
        if value.nil?
          raise ArgumentError,
            "#{Dex.label(klass)} declared `success #{success_type.inspect}` but returned nil. " \
            "Return a #{success_type.inspect}, or declare `success _Nilable(#{success_type.inspect})` " \
            "if nil is a valid result."
        end

        raise ArgumentError,
          "#{Dex.label(klass)} declared `success #{success_type.inspect}` but returned #{value.class}"
      end
    end
  end
end
