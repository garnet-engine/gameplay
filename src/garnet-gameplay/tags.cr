require "json"

module Garnet::Gameplay
  # Hierarchical dotted gameplay tag (e.g. `"Status.Debuff.Burn"`).
  # Matches itself and any ancestor prefix (`"Status.Debuff"`, `"Status"`).
  struct GameplayTag
    getter name : String
    getter segments : Array(String)

    def initialize(name : String)
      cleaned = name.strip
      raise ArgumentError.new("GameplayTag cannot be empty") if cleaned.empty?
      parts = cleaned.split('.')
      if parts.any?(&.empty?)
        raise ArgumentError.new("Invalid GameplayTag #{name.inspect}")
      end
      @name = cleaned
      @segments = parts
    end

    # Returns true if this tag equals *other* or is a descendant of *other*.
    def matches?(other : GameplayTag) : Bool
      return false if @segments.size < other.segments.size
      other.segments.each_with_index do |seg, idx|
        return false unless @segments[idx] == seg
      end
      true
    end

    def matches_exact?(other : GameplayTag) : Bool
      @name == other.name
    end

    def parent? : GameplayTag?
      return if @segments.size <= 1
      GameplayTag.new(@segments[0...-1].join('.'))
    end

    def to_s(io : IO) : Nil
      io << @name
    end

    def to_json(json : JSON::Builder) : Nil
      @name.to_json(json)
    end

    def self.new(pull : JSON::PullParser) : self
      new(pull.read_string)
    end

    def ==(other : GameplayTag) : Bool
      @name == other.name
    end

    def hash(hasher)
      @name.hash(hasher)
    end
  end

  # Set of active `GameplayTag`s with hierarchical parent matching and ref-counted stacking.
  class TagContainer
    @counts = {} of GameplayTag => Int32

    def initialize(tags : Enumerable(GameplayTag | String) = [] of GameplayTag)
      tags.each { |tag| add(tag) }
    end

    def add(tag : GameplayTag | String) : self
      t = tag.is_a?(GameplayTag) ? tag : GameplayTag.new(tag)
      @counts[t] = @counts.fetch(t, 0) + 1
      self
    end

    def remove(tag : GameplayTag | String) : self
      t = tag.is_a?(GameplayTag) ? tag : GameplayTag.new(tag)
      count = @counts[t]?
      return self unless count
      if count <= 1
        @counts.delete(t)
      else
        @counts[t] = count - 1
      end
      self
    end

    def remove_all(tag : GameplayTag | String) : self
      t = tag.is_a?(GameplayTag) ? tag : GameplayTag.new(tag)
      @counts.delete(t)
      self
    end

    # Returns true if any active tag equals or is a child of *tag*.
    def has?(tag : GameplayTag | String) : Bool
      target = tag.is_a?(GameplayTag) ? tag : GameplayTag.new(tag)
      @counts.each_key do |present|
        return true if present.matches?(target)
      end
      false
    end

    def has_exact?(tag : GameplayTag | String) : Bool
      target = tag.is_a?(GameplayTag) ? tag : GameplayTag.new(tag)
      @counts.has_key?(target)
    end

    def has_all?(tags : Enumerable(GameplayTag | String)) : Bool
      tags.all? { |tag| has?(tag) }
    end

    def has_any?(tags : Enumerable(GameplayTag | String)) : Bool
      tags.any? { |tag| has?(tag) }
    end

    def empty? : Bool
      @counts.empty?
    end

    def tags : Array(GameplayTag)
      @counts.keys
    end

    def count(tag : GameplayTag | String) : Int32
      t = tag.is_a?(GameplayTag) ? tag : GameplayTag.new(tag)
      @counts.fetch(t, 0)
    end

    def counts : Hash(GameplayTag, Int32)
      @counts.dup
    end

    def ==(other : TagContainer) : Bool
      @counts == other.@counts
    end

    def to_json(json : JSON::Builder) : Nil
      json.array do
        @counts.keys.sort_by!(&.name).each do |tag|
          @counts[tag].times { json.string(tag.name) }
        end
      end
    end

    def self.new(pull : JSON::PullParser) : self
      container = new
      if pull.kind.begin_array?
        pull.read_array { container.add(pull.read_string) }
      else
        pull.read_object do |name|
          n = pull.read_int.to_i32
          n.times { container.add(name) }
        end
      end
      container
    end

    def self.from_json(input : String | IO) : self
      new(JSON::PullParser.new(input))
    end
  end

  # Boolean query expression over a `TagContainer`.
  enum TagQueryKind
    All
    Any
    None
  end

  struct TagQuery
    include JSON::Serializable

    getter kind : TagQueryKind
    getter tags : Array(GameplayTag)

    def initialize(@kind : TagQueryKind, tags : Enumerable(GameplayTag | String))
      @tags = tags.map { |tag| tag.is_a?(GameplayTag) ? tag : GameplayTag.new(tag) }.to_a
    end

    def self.all(tags : Enumerable(GameplayTag | String)) : self
      new(TagQueryKind::All, tags)
    end

    def self.any(tags : Enumerable(GameplayTag | String)) : self
      new(TagQueryKind::Any, tags)
    end

    def self.none(tags : Enumerable(GameplayTag | String)) : self
      new(TagQueryKind::None, tags)
    end

    def matches?(container : TagContainer) : Bool
      case @kind
      in TagQueryKind::All  then container.has_all?(@tags)
      in TagQueryKind::Any  then container.has_any?(@tags)
      in TagQueryKind::None then !container.has_any?(@tags)
      end
    end
  end
end
