# frozen_string_literal: true

module Dex
  class Pipeline
    Entry = Data.define(:name, :layer)

    def initialize(entries = [])
      @entries = entries.dup
    end

    def dup
      self.class.new(@entries)
    end

    def layers
      @entries.dup.freeze
    end

    def add(name, layer:, before: nil, after: nil, at: nil)
      validate_positioning!(before, after, at)
      if find(name)
        raise ArgumentError,
          "pipeline step :#{name} already exists (#{find(name).layer}). Step names must be unique, " \
          "since before:, after:, and remove refer to them. Pass a distinct as: to use the layer " \
          "under another name, or remove :#{name} first."
      end
      entry = Entry.new(name: name, layer: layer)

      if at == :outer then @entries.unshift(entry)
      elsif at == :inner then @entries.push(entry)
      elsif before then @entries.insert(find_index!(before), entry)
      elsif after then @entries.insert(find_index!(after) + 1, entry)
      else @entries.push(entry)
      end
      self
    end

    def remove(name)
      @entries.reject! { |e| e.name == name }
      self
    end

    def execute(ctx)
      chain = @entries.reverse_each.reduce(-> { yield }) do |next_step, entry|
        -> { entry.layer.new.call(ctx, &next_step) }
      end
      chain.call
    end

    def find(name)
      @entries.find { |e| e.name == name }
    end

    private

    def validate_positioning!(before, after, at)
      count = [before, after, at].count { |v| !v.nil? }
      raise ArgumentError, "specify only one of before:, after:, at:" if count > 1
      raise ArgumentError, "at: must be :outer or :inner" if at && !%i[outer inner].include?(at)
    end

    def find_index!(name)
      idx = @entries.index { |e| e.name == name }
      raise ArgumentError, "pipeline step :#{name} not found" unless idx
      idx
    end
  end
end
