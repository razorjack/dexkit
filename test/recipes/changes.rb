# frozen_string_literal: true

require "open3"
require "ripper"
require_relative "../support/recipe"

module RecipeChanges
  def self.check!
    base = ENV["DEX_RECIPE_BASE"]
    return if !base && !File.exist?(".git")

    base ||= "HEAD"
    return if base.match?(/\A0+\z/)

    changed = git("diff", "--name-only", "--diff-filter=M", "-z", base, "--", "docs").split("\0")
    Recipe.paths.each do |path|
      next unless changed.include?("docs/#{path}")

      previous = git("show", "#{base}:docs/#{path}")
      next unless previous.include?("<!-- recipe: test -->")

      check_update!(path, Recipe.new(path, previous), Recipe.new(path))
    end
  end

  def self.check_update!(path, previous, current)
    return if implementation(previous) == implementation(current)
    return if tokens(previous.fetch("test").code) != tokens(current.fetch("test").code)

    raise "docs/#{path}: the executable recipe changed. Update its test block to exercise the change."
  end

  def self.implementation(recipe)
    recipe.snippets.except("test").map do |name, snippet|
      [name, (name == "fixture") ? snippet.code : tokens(snippet.code)]
    end
  end

  def self.tokens(code)
    Ripper.lex(code).filter_map do |_, event, text, _|
      [event, text] unless %i[on_sp on_nl on_ignored_nl on_comment].include?(event)
    end
  end

  def self.git(*args)
    output, status = Open3.capture2("git", *args)
    raise "Cannot compare recipe pages with #{ENV.fetch("DEX_RECIPE_BASE", "HEAD")}" unless status.success?

    output
  end
end
