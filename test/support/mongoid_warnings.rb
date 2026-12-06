# frozen_string_literal: true

# Mongoid 9.x and the mongo driver emit harmless method-redefined and
# URI-deprecation warnings on Ruby 3.2+. Suppress load-time warnings with
# $VERBOSE and runtime warnings with a Warning filter.
Warning.singleton_class.prepend(Module.new do
  def warn(message, **)
    return if message.include?("/mongoid-") || message.include?("/mongo-")

    super
  end
end)

original_verbose = $VERBOSE
$VERBOSE = nil
require "mongoid"
$VERBOSE = original_verbose
