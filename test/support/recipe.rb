# frozen_string_literal: true

class Recipe
  ROOT = File.expand_path("../../docs", __dir__)
  Snippet = Data.define(:code, :path, :line) do
    def evaluate(target)
      target.module_eval(code, path, line)
    end
  end

  def self.paths
    Dir["*/recipes/**/*.md", base: ROOT].reject { |path| path.end_with?("/index.md") }
  end

  attr_reader :snippets

  def initialize(path, source = File.read(File.join(ROOT, path)))
    @path = "docs/#{path}"
    @snippets = {}
    lines = source.lines
    lines.each_with_index do |line, index|
      next unless line.match?(/\A\s*(?:`{3,}|~{3,})(?:ruby|rb|text)\b/)

      location = "#{@path}:#{index + 1}"
      marker = index.zero? ? "" : lines[index - 1].strip
      next if marker.match?(/\A<!-- example: \S.+ -->\z/)

      name = marker[/\A<!-- recipe: (\w+) -->\z/, 1]
      unless name && line.match?(/\A```(?:ruby|text)\s*\z/)
        raise "#{location}: use <!-- recipe: name --> above a plain ruby or text fence, or <!-- example: reason -->"
      end
      if (name == "fixture") != line.start_with?("```text")
        raise "#{location}: use text only for the fixture block and ruby for all other blocks"
      end
      raise "#{location}: duplicate recipe block #{name}" if snippets.key?(name)

      last = (index + 1...lines.size).find { |i| lines[i].strip == "```" }
      raise "#{location}: unclosed recipe block #{name}" unless last

      code = lines[(index + 1)...last].join
      raise "#{location}: empty recipe block #{name}" if code.strip.empty?

      snippets[name] = Snippet.new(code, @path, index + 2)
    end
    fetch("test")
    raise "#{@path}: include the implementation under test" if snippets.except("test", "fixture", "schema").empty?
  end

  def fetch(name)
    snippets.fetch(name) { raise "#{@path}: missing <!-- recipe: #{name} --> block" }
  end
end
