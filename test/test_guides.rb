# frozen_string_literal: true

require "test_helper"
require "dex/guides"

class TestGuides < Minitest::Test
  def test_lists_every_shipped_guide
    shipped = Dir.children(Dex::Guides::ROOT).sort

    assert_equal shipped, Dex::Guides::ALL.map(&:file).sort
  end

  def test_index_names_the_installed_version
    assert_equal "dexkit #{Dex::VERSION} guides for coding agents", Dex::Guides.index.lines.first.chomp
  end

  def test_index_gives_each_guide_a_readable_path_and_its_size
    index = Dex::Guides.index

    Dex::Guides::ALL.each do |guide|
      content = File.read(guide.path)
      size = "#{guide.file} (#{content.lines.count} lines, #{(content.bytesize / 1024.0).round} KB)"

      assert_includes index, size
      assert_includes index, "  #{guide.covers}: #{guide.topics}\n"
      assert_includes index, "  #{guide.path}\n"
      assert_equal File.expand_path(guide.path), guide.path
    end
  end

  def test_index_separates_guides_with_one_blank_line
    index = Dex::Guides.index

    refute_match(/\n{3,}/, index)
    assert index.end_with?("PRIMITIVES.md\n")
  end
end
