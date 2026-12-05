require "garnet-reflect"
require "./tags"
require "./abilities"

module Garnet::Reflect
  module Codec
    # ---- GameplayTag ----

    def self.kind(type : Garnet::Gameplay::GameplayTag.class) : FieldKind
      FieldKind::GameplayTag
    end

    def self.read_scalar(value : Garnet::Gameplay::GameplayTag, lane : Int32 = -1) : ScalarValue
      value.name
    end

    def self.write_binary(writer : BinaryWriter, value : Garnet::Gameplay::GameplayTag, quant : Quantization? = nil) : Nil
      writer.write_string(value.name)
    end

    def self.read_binary(reader : BinaryReader, type : Garnet::Gameplay::GameplayTag.class, quant : Quantization? = nil) : Garnet::Gameplay::GameplayTag
      Garnet::Gameplay::GameplayTag.new(reader.read_string)
    end

    def self.write_json(builder : JSON::Builder, value : Garnet::Gameplay::GameplayTag) : Nil
      builder.string(value.name)
    end

    def self.read_json(parser : JSON::PullParser, type : Garnet::Gameplay::GameplayTag.class) : Garnet::Gameplay::GameplayTag
      Garnet::Gameplay::GameplayTag.new(parser.read_string)
    end

    # ---- TagContainer ----

    def self.kind(type : Garnet::Gameplay::TagContainer.class) : FieldKind
      FieldKind::TagContainer
    end

    def self.write_binary(writer : BinaryWriter, value : Garnet::Gameplay::TagContainer, quant : Quantization? = nil) : Nil
      counts = value.counts
      writer.write_varuint(counts.size.to_u64)
      counts.each do |tag, count|
        writer.write_string(tag.name)
        writer.write_varuint(count.to_u64)
      end
    end

    def self.read_binary(reader : BinaryReader, type : Garnet::Gameplay::TagContainer.class, quant : Quantization? = nil) : Garnet::Gameplay::TagContainer
      container = Garnet::Gameplay::TagContainer.new
      entries = reader.read_varuint.to_i32
      entries.times do
        name = reader.read_string
        count = reader.read_varuint.to_i32
        count.times { container.add(name) }
      end
      container
    end

    def self.write_json(builder : JSON::Builder, value : Garnet::Gameplay::TagContainer) : Nil
      value.to_json(builder)
    end

    def self.read_json(parser : JSON::PullParser, type : Garnet::Gameplay::TagContainer.class) : Garnet::Gameplay::TagContainer
      Garnet::Gameplay::TagContainer.new(parser)
    end

    # ---- TagQuery ----

    def self.kind(type : Garnet::Gameplay::TagQuery.class) : FieldKind
      FieldKind::Custom
    end

    def self.write_binary(writer : BinaryWriter, value : Garnet::Gameplay::TagQuery, quant : Quantization? = nil) : Nil
      writer.write_u8(value.kind.value.to_u8)
      writer.write_varuint(value.tags.size.to_u64)
      value.tags.each { |tag| writer.write_string(tag.name) }
    end

    def self.read_binary(reader : BinaryReader, type : Garnet::Gameplay::TagQuery.class, quant : Quantization? = nil) : Garnet::Gameplay::TagQuery
      kind = Garnet::Gameplay::TagQueryKind.from_value(reader.read_u8.to_i32)
      count = reader.read_varuint.to_i32
      tags = Array(Garnet::Gameplay::GameplayTag).new(count) { Garnet::Gameplay::GameplayTag.new(reader.read_string) }
      Garnet::Gameplay::TagQuery.new(kind, tags)
    end

    def self.write_json(builder : JSON::Builder, value : Garnet::Gameplay::TagQuery) : Nil
      builder.object do
        builder.field("kind", value.kind.to_s.underscore)
        builder.field("tags") do
          builder.array do
            value.tags.each { |tag| builder.string(tag.name) }
          end
        end
      end
    end

    def self.read_json(parser : JSON::PullParser, type : Garnet::Gameplay::TagQuery.class) : Garnet::Gameplay::TagQuery
      kind = Garnet::Gameplay::TagQueryKind::All
      tags = [] of Garnet::Gameplay::GameplayTag
      parser.read_object do |key|
        case key
        when "kind" then kind = read_json(parser, Garnet::Gameplay::TagQueryKind)
        when "tags" then parser.read_array { tags << Garnet::Gameplay::GameplayTag.new(parser.read_string) }
        else             parser.skip
        end
      end
      Garnet::Gameplay::TagQuery.new(kind, tags)
    end

    # ---- AttributeValue (finite-safe JSON bounds) ----

    def self.kind(type : Garnet::Gameplay::AttributeValue.class) : FieldKind
      FieldKind::Custom
    end

    def self.lane_index(type : Garnet::Gameplay::AttributeValue.class, name : String) : Int32?
      case name
      when "base", "0"    then 0
      when "current", "1" then 1
      end
    end

    def self.read_scalar(value : Garnet::Gameplay::AttributeValue, lane : Int32 = -1) : ScalarValue
      case lane
      when 0     then value.base
      when 1, -1 then value.current
      end
    end

    def self.with_scalar(current : Garnet::Gameplay::AttributeValue, scalar : Float64, lane : Int32 = -1) : Garnet::Gameplay::AttributeValue
      case lane
      when 0     then current.with_base(scalar)
      when 1, -1 then current.with_current(scalar)
      else            current
      end
    end

    def self.write_binary(writer : BinaryWriter, value : Garnet::Gameplay::AttributeValue, quant : Quantization? = nil) : Nil
      writer.write_f64(value.base)
      writer.write_f64(value.current)
      writer.write_f64(value.min)
      writer.write_f64(value.max)
    end

    def self.read_binary(reader : BinaryReader, type : Garnet::Gameplay::AttributeValue.class, quant : Quantization? = nil) : Garnet::Gameplay::AttributeValue
      base = reader.read_f64
      current = reader.read_f64
      min = reader.read_f64
      max = reader.read_f64
      Garnet::Gameplay::AttributeValue.new(base, min, max, current)
    end

    def self.write_json(builder : JSON::Builder, value : Garnet::Gameplay::AttributeValue) : Nil
      builder.object do
        builder.field("base", value.base)
        builder.field("current", value.current)
        if value.min.finite?
          builder.field("min", value.min)
        else
          builder.field("min", nil)
        end
        if value.max.finite?
          builder.field("max", value.max)
        else
          builder.field("max", nil)
        end
      end
    end

    def self.read_json(parser : JSON::PullParser, type : Garnet::Gameplay::AttributeValue.class) : Garnet::Gameplay::AttributeValue
      base = 0.0
      current : Float64? = nil
      min = -Float64::INFINITY
      max = Float64::INFINITY
      parser.read_object do |key|
        case key
        when "base"    then base = read_json(parser, Float64)
        when "current" then current = read_json(parser, Float64)
        when "min"     then min = read_optional_bound(parser, -Float64::INFINITY)
        when "max"     then max = read_optional_bound(parser, Float64::INFINITY)
        else                parser.skip
        end
      end
      Garnet::Gameplay::AttributeValue.new(base, min, max, current)
    end

    private def self.read_optional_bound(parser : JSON::PullParser, default : Float64) : Float64
      if parser.kind.null?
        parser.read_null
        default
      else
        read_json(parser, Float64)
      end
    end
  end
end
