# frozen_string_literal: true

require "test_helper"
require_relative "changes"

class RecipeCoverageTest < Minitest::Test
  PAGE = <<~MARKDOWN
    <!-- recipe: query -->
    ```ruby
    class Search; end
    ```

    <!-- recipe: test -->
    ```ruby
    assert Search.new
    ```
  MARKDOWN

  def test_every_recipe_publishes_executable_code_and_tests
    refute_empty Recipe.paths
    Recipe.paths.each do |path|
      recipe = Recipe.new(path)
      assert_match(/\b(?:assert|refute)\w*\b/, recipe.fetch("test").code, path)
    end
    RecipeChanges.check!
  end

  def test_a_page_cannot_silently_drop_or_duplicate_a_block
    {
      PAGE.split("<!-- recipe: test").first => /missing .*test/,
      PAGE.sub("recipe: test", "recipe: query") => /duplicate recipe block query/,
      PAGE.sub("<!-- recipe: query -->", "") => /sample.md:2: use/,
      PAGE.sub("```ruby", "```ruby {1}") => /sample.md:2: use/,
      PAGE.delete_suffix("```\n") => /unclosed recipe block test/
    }.each do |source, message|
      error = assert_raises(RuntimeError) { Recipe.new("sample.md", source) }
      assert_match message, error.message
    end
  end

  def test_only_executable_changes_require_new_test_code
    old = Recipe.new("sample.md", PAGE)
    edited = PAGE.sub("class Search", "class Search < Base")
    error = assert_raises(RuntimeError) do
      RecipeChanges.check_update!("sample.md", old, Recipe.new("sample.md", edited))
    end
    assert_match(/Update its test block/, error.message)
    assert_raises(RuntimeError) do
      comment = edited.sub("assert Search.new", "assert Search.new # unchanged")
      RecipeChanges.check_update!("sample.md", old, Recipe.new("sample.md", comment))
    end

    ["# Title\n#{PAGE}", PAGE.sub("class Search", "class  Search"),
      edited.sub("assert Search.new", "assert_kind_of Base, Search.new")].each do |source|
      RecipeChanges.check_update!("sample.md", old, Recipe.new("sample.md", source))
    end
  end
end
