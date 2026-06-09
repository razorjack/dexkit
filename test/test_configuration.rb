# frozen_string_literal: true

require "test_helper"

class TestConfiguration < Minitest::Test
  def teardown
    Dex.configure { |c| c.service_name = nil }
    super
  end

  def test_service_name_defaults_to_nil
    Dex.configure { |c| c.service_name = nil }
    assert_nil Dex.configuration.service_name
  end

  def test_warn_falls_back_to_kernel_warn_without_rails
    assert_output(nil, /\[Dex\] something happened/) { Dex.warn("something happened") }
  end

  def test_service_name_roundtrip
    Dex.configure { |c| c.service_name = "orders" }
    assert_equal "orders", Dex.configuration.service_name
  end

  def test_service_name_rejects_non_string
    assert_raises(ArgumentError) { Dex.configuration.service_name = :orders }
    assert_raises(ArgumentError) { Dex.configuration.service_name = 42 }
  end

  def test_service_name_rejects_empty_string
    err = assert_raises(ArgumentError) { Dex.configuration.service_name = "" }
    assert_match(/non-blank String/, err.message)
  end

  def test_service_name_rejects_whitespace_only
    assert_raises(ArgumentError) { Dex.configuration.service_name = "   " }
  end

  def test_service_name_accepts_nil_to_reset
    Dex.configure { |c| c.service_name = "orders" }
    Dex.configure { |c| c.service_name = nil }
    assert_nil Dex.configuration.service_name
  end

  def test_service_name_error_message_shows_the_bad_value
    err = assert_raises(ArgumentError) { Dex.configuration.service_name = :foo }
    assert_match(/:foo/, err.message)
    assert_match(/non-blank String or nil/, err.message)
  end
end
