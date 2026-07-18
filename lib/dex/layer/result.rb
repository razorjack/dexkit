# frozen_string_literal: true

module Dex
  class Layer
    class Result < Layer
      def self.success_type(klass)
        inherited_value(klass, :@_success_type)
      end

      def self.declared_errors(klass)
        inherited_list(klass, :@_declared_errors).uniq
      end

      # The declared message for a code, nearest definition winning. nil when
      # the code was declared without a message.
      def self.error_message(klass, code)
        inherited_list(klass, :@_declared_error_messages) { |h| [h] }
          .reduce({}, :merge)[code]
      end

      # Canonical ordering for a code's sources in the catalog.
      ERROR_SOURCE_ORDER = { declared: 0, guard: 1, rescue: 2 }.freeze

      # Shared registration path for `error` (source :declared) and guard
      # auto-declaration (source :guard). Keeps the fast error!-validation
      # ivars and the source-tagged catalog entries in sync.
      def self.register_error(klass, code, message, source:)
        errors = klass.instance_variable_get(:@_declared_errors)
        klass.instance_variable_set(:@_declared_errors, errors = []) unless errors
        errors << code

        if message
          messages = klass.instance_variable_get(:@_declared_error_messages)
          klass.instance_variable_set(:@_declared_error_messages, messages = {}) unless messages
          messages[code] = message
        end

        definitions = klass.instance_variable_get(:@_error_definitions)
        klass.instance_variable_set(:@_error_definitions, definitions = []) unless definitions
        definitions << { code: code, message: message, source: source }
      end

      # The complete public error catalog: every code the class can
      # produce, with its static message (nearest explicit `error code,
      # "message"` winning) and the sources it is reachable from
      # (:declared, :guard, :rescue). A code with conflicting static
      # messages and no explicit declared message is flagged ambiguous.
      def self.error_definitions(klass)
        entries = inherited_list(klass, :@_error_definitions)
        if defined?(Dex::Layer::Rescue)
          entries += Dex::Layer::Rescue.handlers(klass).map do |handler|
            { code: handler[:code], message: handler[:message], source: :rescue }
          end
        end

        entries.group_by { |entry| entry[:code] }.map do |code, group|
          sources = group.map { |entry| entry[:source] }.uniq.sort_by { |s| ERROR_SOURCE_ORDER.fetch(s, 99) }
          declared = group.filter_map { |entry| entry[:message] if entry[:source] == :declared }

          if declared.any?
            { code: code, message: declared.last, sources: sources, ambiguous: false }
          else
            static = group.filter_map { |entry| entry[:message] }.uniq
            {
              code: code,
              message: (static.size == 1) ? static.first : nil,
              sources: sources,
              ambiguous: static.size > 1
            }
          end
        end
      end

      # Human-readable class label for error messages; anonymous classes
      # fall back to their nearest named ancestor.
      def self.source_label(klass)
        klass.name || klass.superclass&.name || "Anonymous"
      end

      module DSL
        def success(type)
          @_success_type = type
        end

        def error(*codes)
          message = codes.pop if codes.last.is_a?(String)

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
              "#{Result.source_label(self.class)} called error! with #{code.inspect} (#{code.class}). " \
              "Error codes must be Symbols, e.g. error!(:not_found)."
          end

          declared = Result.declared_errors(self.class)
          if declared.any? && !declared.include?(code)
            raise ArgumentError,
              "#{Result.source_label(self.class)} called error! with undeclared code #{code.inspect}. " \
              "Declared codes: #{declared.inspect}. Declare it with `error #{code.inspect}` " \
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
              "#{Result.source_label(self.class)} called success! with both a value (#{value.inspect}) " \
              "and keyword attributes (#{attrs.inspect}). Pass one or the other."
          end

          throw(:_dex_halt, Dex::Halt.new(type: :success, value: attrs.empty? ? value : attrs))
        end
      end

      def call(ctx, &next_step)
        interceptor = Dex::HaltInterceptor.new { next_step.call }
        if interceptor.error?
          h = interceptor.halt
          raise Dex::Error.new(h.error_code, h.error_message, details: h.error_details)
        end
        validate_success_type!(ctx, interceptor.result)
        interceptor.result
      end

      private

      def validate_success_type!(ctx, value)
        success_type = Result.success_type(ctx.operation.class)
        return unless success_type
        return if success_type === value

        klass = ctx.operation.class
        if value.nil?
          raise ArgumentError,
            "#{Result.source_label(klass)} declared `success #{success_type.inspect}` but returned nil. " \
            "Return a #{success_type.inspect}, or declare `success _Nilable(#{success_type.inspect})` " \
            "if nil is a valid result."
        end

        raise ArgumentError,
          "#{Result.source_label(klass)} declared `success #{success_type.inspect}` but returned #{value.class}"
      end
    end
  end
end
