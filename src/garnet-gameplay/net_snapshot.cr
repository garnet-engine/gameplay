require "garnet-reflect"
require "./abilities"

module Garnet::Gameplay
  # Compact binary & JSON snapshot of one attribute's values.
  @[Garnet::Reflect::Type(id: "gameplay.attribute_snapshot")]
  struct AttributeSnapshot
    include Garnet::Reflect::Object

    @[Garnet::Reflect::Field]
    getter name : String

    @[Garnet::Reflect::Field]
    getter base : Float64

    @[Garnet::Reflect::Field]
    getter current : Float64

    def initialize(@name : String = "", @base : Float64 = 0.0, @current : Float64 = 0.0)
    end
  end

  # Compact binary & JSON snapshot of one active `GameplayEffect`.
  @[Garnet::Reflect::Type(id: "gameplay.active_effect_snapshot")]
  struct ActiveEffectSnapshot
    include Garnet::Reflect::Object

    @[Garnet::Reflect::Field]
    getter effect_id : String

    @[Garnet::Reflect::Field]
    getter remaining : Float64

    @[Garnet::Reflect::Field]
    getter period_timer : Float64

    @[Garnet::Reflect::Field]
    getter stacks : Int32

    def initialize(
      @effect_id : String = "",
      @remaining : Float64 = 0.0,
      @period_timer : Float64 = 0.0,
      @stacks : Int32 = 1,
    )
    end
  end

  # Compact binary & JSON snapshot of one active ability cooldown.
  @[Garnet::Reflect::Type(id: "gameplay.cooldown_snapshot")]
  struct CooldownSnapshot
    include Garnet::Reflect::Object

    @[Garnet::Reflect::Field]
    getter ability_id : String

    @[Garnet::Reflect::Field]
    getter remaining : Float64

    def initialize(@ability_id : String = "", @remaining : Float64 = 0.0)
    end
  end

  # Full authoritative network snapshot of an `AbilitySystem` (attributes,
  # loose tags, active effects by ID + timers/stacks, and cooldowns).
  #
  # Encodes cleanly to compact binary via `#to_binary` / `.from_binary` (using
  # `Garnet::Reflect::BinaryWriter`/`BinaryReader`) or JSON via `reflect_to_json`.
  @[Garnet::Reflect::Type(id: "gameplay.ability_snapshot")]
  struct AbilitySnapshot
    include Garnet::Reflect::Object

    @[Garnet::Reflect::Field]
    getter attributes : Array(AttributeSnapshot)

    @[Garnet::Reflect::Field]
    getter tags : Array(String)

    @[Garnet::Reflect::Field]
    getter active_effects : Array(ActiveEffectSnapshot)

    @[Garnet::Reflect::Field]
    getter cooldowns : Array(CooldownSnapshot)

    def initialize(
      @attributes : Array(AttributeSnapshot) = [] of AttributeSnapshot,
      @tags : Array(String) = [] of String,
      @active_effects : Array(ActiveEffectSnapshot) = [] of ActiveEffectSnapshot,
      @cooldowns : Array(CooldownSnapshot) = [] of CooldownSnapshot,
    )
    end

    # Serializes this snapshot to compact binary bytes.
    def to_binary : Bytes
      writer = Garnet::Reflect::BinaryWriter.new
      reflect_write_binary(writer)
      writer.to_slice.dup
    end

    # Deserializes a snapshot from compact binary bytes produced by `#to_binary`.
    def self.from_binary(bytes : Bytes) : self
      reader = Garnet::Reflect::BinaryReader.new(bytes)
      reflect_read_binary(reader)
    end
  end

  class AbilitySystem
    # Captures a deterministic snapshot of this `AbilitySystem`.
    #
    # By default (`include_predicted: false`), only confirmed authoritative
    # active effects are captured so server replication never leaks speculative
    # client state.
    def snapshot(*, include_predicted : Bool = false) : AbilitySnapshot
      attrs = [] of AttributeSnapshot
      @attributes.each do |sym, attr_val|
        attrs << AttributeSnapshot.new(sym.to_s, attr_val.base, attr_val.current)
      end

      effects = [] of ActiveEffectSnapshot
      @active_effects.each do |active|
        next if !include_predicted && active.predicted?
        effects << ActiveEffectSnapshot.new(
          active.effect.id,
          active.remaining,
          active.period_timer,
          active.stacks
        )
      end

      # Store only loose tags (tags not already granted by captured effects) so
      # restoring doesn't double-count effect-granted tags.
      tag_counts = @tags.counts.dup
      @active_effects.each do |active|
        next if !include_predicted && active.predicted?
        active.effect.granted_tags.each do |tag|
          if cur = tag_counts[tag]?
            if cur <= 1
              tag_counts.delete(tag)
            else
              tag_counts[tag] = cur - 1
            end
          end
        end
      end
      loose = [] of String
      tag_counts.each do |tag, count|
        count.times { loose << tag.to_s }
      end

      cds = [] of CooldownSnapshot
      @cooldowns.each do |ability_id, remaining|
        cds << CooldownSnapshot.new(ability_id, remaining) if remaining > 0.0
      end

      AbilitySnapshot.new(attrs, loose, effects, cds)
    end

    # Restores this `AbilitySystem` from an authoritative `AbilitySnapshot`,
    # looking up active effect definitions in *effect_registry*.
    def restore(snap : AbilitySnapshot, effect_registry : GameplayEffectRegistry) : Nil
      reset_for_restore

      attr_by_name = {} of String => Symbol
      @attributes.names.each { |sym| attr_by_name[sym.to_s] = sym }
      snap.attributes.each do |attr_snap|
        if sym = attr_by_name[attr_snap.name]?
          @attributes.set_base(sym, attr_snap.base)
        end
      end

      snap.tags.each { |tag_str| @tags.add(tag_str) }

      snap.active_effects.each do |eff_snap|
        effect = effect_registry[eff_snap.effect_id]? || next
        active = ActiveEffect.new(effect)
        active.remaining = eff_snap.remaining
        active.period_timer = eff_snap.period_timer
        active.stacks = eff_snap.stacks
        attach_restored_effect(active)
        effect.granted_tags.each { |tag| @tags.add(tag) }
      end

      snap.cooldowns.each do |cd_snap|
        set_cooldown_raw(cd_snap.ability_id, cd_snap.remaining)
      end

      refresh_attributes
    end
  end
end
