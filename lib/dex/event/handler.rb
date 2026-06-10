# frozen_string_literal: true

module Dex
  class Event
    class Handler
      include Dex::Executable

      extend Registry

      def self.deregister(klass)
        if klass.respond_to?(:handled_events)
          klass.handled_events.each { |ec| Bus.unsubscribe(ec, klass) }
        end
        super
      end

      # Handlers ship :handler_started / :handler_finished as their own
      # instrumentation channel. They must NOT double-fire the generic
      # :operation_* events from Executable.
      def self._emits_operation_lifecycle?
        false
      end

      attr_reader :event

      def self.on(*event_classes)
        raise ArgumentError, "on requires at least one event class" if event_classes.empty?

        event_classes.each do |ec|
          Event.validate_event_class!(ec)
          Bus.subscribe(ec, self)
          @_handled_events ||= []
          @_handled_events << ec unless @_handled_events.include?(ec)
        end
      end

      def self.handled_events
        defined?(@_handled_events) ? @_handled_events.dup.freeze : [].freeze
      end

      def self.to_h
        h = {}
        h[:name] = name if name
        event_names = handled_events.filter_map(&:name)
        h[:events] = event_names unless event_names.empty?
        h[:mode] = _event_handler_mode
        retry_config = _event_handler_retry_config
        if retry_config
          h[:retries] = retry_config[:count]
          wait = retry_config[:wait]
          h[:retry_wait] = (wait.is_a?(Proc) ? "custom" : wait) if wait
        end
        tx_s = settings_for(:transaction)
        h[:transaction] = tx_s.fetch(:enabled, false)
        h[:pipeline] = pipeline.layers.map(&:name)
        h
      end

      def self.export(format: :hash)
        raise ArgumentError, "unknown format: #{format.inspect}. Known: :hash" unless format == :hash

        registry.sort_by(&:name).map(&:to_h)
      end

      VALID_MODES = %i[inline async].freeze

      # One validation path for everything that accepts a handler mode: the
      # mode DSL, Dex::Event.with_handler_mode, and
      # Dex.configuration.event_handler_mode=. subject names the thing being
      # set so each message stays prescriptive.
      def self.validate_mode!(mode, subject:, inline_alternative: "use :inline")
        unless VALID_MODES.include?(mode)
          raise ArgumentError, "#{subject} must be one of #{VALID_MODES.inspect}, got #{mode.inspect}"
        end

        return unless mode == :async && !defined?(ActiveJob::Base)

        raise LoadError,
          "#{subject} cannot be :async because ActiveJob is not loaded. " \
          "Add 'activejob' to your Gemfile, or #{inline_alternative}."
      end

      def self.mode(name)
        validate_mode!(name,
          subject: "#{self.name || "Handler"} mode",
          inline_alternative: "declare `mode :inline` to run the handler in the publisher's call stack")

        if name == :inline && defined?(@_event_handler_retries) && @_event_handler_retries
          raise ArgumentError,
            "#{self.name || "Handler"} declares `mode :inline` but `retries` is already set. " \
            "`retries` applies only to async handlers. " \
            "Remove `retries` or declare `mode :async`."
        end

        @_event_handler_mode = name
      end

      def self._event_handler_mode
        if defined?(@_event_handler_mode) && @_event_handler_mode
          @_event_handler_mode
        elsif superclass.respond_to?(:_event_handler_mode) && superclass != Dex::Event::Handler
          superclass._event_handler_mode
        else
          Dex.configuration.event_handler_mode
        end
      end

      def self.retries(count, **opts)
        validate_options!(opts, %i[wait], :retries)
        raise ArgumentError, "retries count must be a positive Integer" unless count.is_a?(Integer) && count > 0

        if opts.key?(:wait)
          wait = opts[:wait]
          unless wait.is_a?(Numeric) || wait.is_a?(Proc)
            raise ArgumentError, "wait: must be Numeric or Proc"
          end
        end

        if defined?(@_event_handler_mode) && @_event_handler_mode == :inline
          raise ArgumentError,
            "#{name || "Handler"} declares `retries` but `mode :inline` is already set. " \
            "`retries` applies only to async handlers. " \
            "Remove `retries` or declare `mode :async`."
        end

        @_event_handler_retries = { count: count, **opts }
      end

      def self._event_handler_retry_config
        # Retries only apply to async handlers. If the effective mode is :inline,
        # an inherited retry config is dead weight — don't let introspection lie.
        return nil if _event_handler_mode == :inline

        if defined?(@_event_handler_retries)
          @_event_handler_retries
        elsif superclass.respond_to?(:_event_handler_retry_config)
          superclass._event_handler_retry_config
        end
      end

      def self._event_handle(event)
        execution_id = Dex::Id.generate("hd_")
        auto_started = Dex::Trace.ensure_started!(trace_id: event.trace_id)
        Dex::Trace.push(
          type: :handler,
          id: execution_id,
          class: name,
          event_class: event.class.name,
          event_id: event.id,
          event_ancestry: event.metadata.event_ancestry
        )
        pushed = true

        handler_payload = {
          class: self,
          execution_id: execution_id,
          event_class: event.class,
          event_id: event.id
        }

        begin
          Dex::Instrumentation.lifecycle(
            start_event: :handler_started,
            finish_event: :handler_finished,
            source: self,
            start_payload: handler_payload,
            finish_payload: -> { handler_payload }
          ) do
            instance = new
            instance.instance_variable_set(:@event, event)
            instance.instance_variable_set(:@_dex_execution_id, execution_id)
            instance.send(:call!)
          end
        ensure
          Dex::Trace.pop if pushed
          Dex::Trace.stop! if auto_started
        end
      end

      def self._event_handle_from_payload(event_class_name, payload, metadata_hash)
        event = Dex::Event.reconstruct(event_class_name, payload, metadata_hash)
        _event_handle(event)
      end

      use Layer::Transaction
      use Layer::Callback

      transaction false
      private :call
      private :call!

      # Guard must be defined after `include Executable` (which defines #call/#call!).
      def self.method_added(method_name)
        super

        if method_name == :call || method_name == :call!
          raise ArgumentError, "#{name || "Handler"} must not define ##{method_name} — define #perform instead"
        end

        private :perform if method_name == :perform
      end

      def perform
        raise NotImplementedError, "#{self.class.name} must implement #perform"
      end
    end
  end
end
