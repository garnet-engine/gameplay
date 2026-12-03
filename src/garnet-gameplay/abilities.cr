require "garnet-ecs"
require "./tags"

module Garnet::Gameplay
  # How an `AttributeModifier` alters an attribute value.
  enum ModifierOp
    Add
    Multiply
    Override
  end

  # Single attribute modification applied by a `GameplayEffect`.
  record AttributeModifier, attribute : Symbol, op : ModifierOp, magnitude : Float64

  # Duration policy for a `GameplayEffect`.
  enum EffectPolicy
    Instant
    Duration
    Infinite
  end

  # Named bounded numeric gameplay attribute (e.g. `:health`, `:mana`, `:speed`).
  struct AttributeValue
    getter base : Float64
    getter current : Float64
    getter min : Float64
    getter max : Float64

    def initialize(@base : Float64, @min : Float64 = -Float64::INFINITY, @max : Float64 = Float64::INFINITY,
                   current : Float64? = nil)
      @current = (current || @base).clamp(@min, @max)
    end

    def with_base(value : Float64) : self
      clamped = value.clamp(@min, @max)
      self.class.new(clamped, @min, @max, clamped)
    end

    def with_current(value : Float64) : self
      self.class.new(@base, @min, @max, value.clamp(@min, @max))
    end
  end

  # Collection of named gameplay attributes recalculated cleanly when effects change.
  class AttributeSet
    @values = {} of Symbol => AttributeValue

    def define(name : Symbol, base : Float64, *, min : Float64 = -Float64::INFINITY,
               max : Float64 = Float64::INFINITY) : self
      @values[name] = AttributeValue.new(base, min, max)
      self
    end

    def [](name : Symbol) : Float64
      (@values[name]? || raise KeyError.new("Unknown attribute #{name}")).current
    end

    def base(name : Symbol) : Float64
      (@values[name]? || raise KeyError.new("Unknown attribute #{name}")).base
    end

    def set_base(name : Symbol, value : Float64) : Nil
      attr = @values[name]? || raise KeyError.new("Unknown attribute #{name}")
      @values[name] = attr.with_base(value)
    end

    def set_current(name : Symbol, value : Float64) : Nil
      attr = @values[name]? || raise KeyError.new("Unknown attribute #{name}")
      @values[name] = attr.with_current(value)
    end

    def has?(name : Symbol) : Bool
      @values.has_key?(name)
    end

    def names : Array(Symbol)
      @values.keys
    end

    def reset_current_to_base : Nil
      @values.each do |name, attr|
        @values[name] = attr.with_current(attr.base)
      end
    end
  end

  # Data definition of a buff, debuff, damage packet, or periodic status effect.
  struct GameplayEffect
    getter id : String
    getter policy : EffectPolicy
    getter duration : Float64
    getter period : Float64
    getter max_stacks : Int32
    getter modifiers : Array(AttributeModifier)
    getter granted_tags : Array(GameplayTag)

    def initialize(
      @id : String,
      @policy : EffectPolicy = EffectPolicy::Instant,
      *,
      @duration : Float64 = 0.0,
      @period : Float64 = 0.0,
      @max_stacks : Int32 = 1,
      @modifiers : Array(AttributeModifier) = [] of AttributeModifier,
      granted_tags : Enumerable(GameplayTag | String) = [] of GameplayTag,
    )
      @granted_tags = granted_tags.map { |tag| tag.is_a?(GameplayTag) ? tag : GameplayTag.new(tag) }.to_a
    end
  end

  # Active runtime instance of a non-instant `GameplayEffect`.
  class ActiveEffect
    getter effect : GameplayEffect
    property remaining : Float64
    property period_timer : Float64
    property stacks : Int32 = 1

    def initialize(@effect : GameplayEffect)
      @remaining = @effect.duration
      @period_timer = @effect.period
    end

    def expired? : Bool
      @effect.policy.duration? && @remaining <= 0.0
    end
  end

  # Tag-gated gameplay ability with optional cooldown and attribute cost.
  class GameplayAbility
    getter id : String
    getter required_tags : Array(GameplayTag)
    getter blocked_tags : Array(GameplayTag)
    getter cooldown : Float64
    getter cost : AttributeModifier?
    getter on_activate : Proc(AbilitySystem, Nil)

    def initialize(
      @id : String,
      *,
      required_tags : Enumerable(GameplayTag | String) = [] of GameplayTag,
      blocked_tags : Enumerable(GameplayTag | String) = [] of GameplayTag,
      @cooldown : Float64 = 0.0,
      @cost : AttributeModifier? = nil,
      &@on_activate : AbilitySystem -> Nil
    )
      @required_tags = required_tags.map { |tag| tag.is_a?(GameplayTag) ? tag : GameplayTag.new(tag) }.to_a
      @blocked_tags = blocked_tags.map { |tag| tag.is_a?(GameplayTag) ? tag : GameplayTag.new(tag) }.to_a
    end
  end

  # Per-actor Gameplay Ability System controller managing attributes, tags, active effects,
  # periodic ticks, cooldowns, and ability activation.
  class AbilitySystem
    getter attributes = AttributeSet.new
    getter tags = TagContainer.new
    getter active_effects = [] of ActiveEffect
    getter abilities = {} of String => GameplayAbility
    @cooldowns = {} of String => Float64

    def grant_ability(ability : GameplayAbility) : self
      @abilities[ability.id] = ability
      self
    end

    def cooldown_remaining(ability_id : String) : Float64
      @cooldowns.fetch(ability_id, 0.0)
    end

    def can_activate?(ability_id : String) : Bool
      ability = @abilities[ability_id]? || return false
      return false if cooldown_remaining(ability_id) > 0.0
      return false unless @tags.has_all?(ability.required_tags)
      return false if @tags.has_any?(ability.blocked_tags)
      if cost = ability.cost
        return false unless @attributes.has?(cost.attribute)
        return false if @attributes[cost.attribute] + cost.magnitude < 0.0
      end
      true
    end

    def try_activate(ability_id : String) : Bool
      return false unless can_activate?(ability_id)
      ability = @abilities[ability_id]
      if cost = ability.cost
        apply_instant_modifier(cost)
      end
      @cooldowns[ability_id] = ability.cooldown if ability.cooldown > 0.0
      ability.on_activate.call(self)
      true
    end

    def apply_effect(effect : GameplayEffect) : Nil
      if effect.policy.instant?
        effect.modifiers.each { |mod| apply_instant_modifier(mod) }
        return
      end
      if existing = @active_effects.find { |active| active.effect.id == effect.id }
        existing.stacks = {existing.stacks + 1, effect.max_stacks}.min
        existing.remaining = effect.duration if effect.policy.duration?
      else
        @active_effects << ActiveEffect.new(effect)
        effect.granted_tags.each { |tag| @tags.add(tag) }
      end
      recalculate_attributes
    end

    def remove_effect(effect_id : String) : Bool
      removed = false
      @active_effects.reject! do |active|
        if active.effect.id == effect_id
          active.effect.granted_tags.each { |tag| @tags.remove(tag) }
          removed = true
          true
        else
          false
        end
      end
      recalculate_attributes if removed
      removed
    end

    def tick(dt : Float64) : Nil
      tick_cooldowns(dt)
      tick_effects(dt)
    end

    private def tick_cooldowns(dt : Float64) : Nil
      expired = [] of String
      @cooldowns.each do |key, rem|
        next_rem = rem - dt
        if next_rem <= 0.0
          expired << key
        else
          @cooldowns[key] = next_rem
        end
      end
      expired.each { |key| @cooldowns.delete(key) }
    end

    private def tick_effects(dt : Float64) : Nil
      changed = false
      @active_effects.each do |active|
        active.remaining -= dt if active.effect.policy.duration?
        if active.effect.period > 0.0
          active.period_timer -= dt
          while active.period_timer <= 0.0
            active.period_timer += active.effect.period
            active.stacks.times do
              active.effect.modifiers.each { |mod| apply_instant_modifier(mod) }
            end
          end
        end
      end
      @active_effects.reject! do |active|
        if active.expired?
          active.effect.granted_tags.each { |tag| @tags.remove(tag) }
          changed = true
          true
        else
          false
        end
      end
      recalculate_attributes if changed
    end

    private def apply_instant_modifier(mod : AttributeModifier) : Nil
      return unless @attributes.has?(mod.attribute)
      cur = @attributes.base(mod.attribute)
      updated = case mod.op
                in .add?      then cur + mod.magnitude
                in .multiply? then cur * mod.magnitude
                in .override? then mod.magnitude
                end
      @attributes.set_base(mod.attribute, updated)
      recalculate_attributes
    end

    private def recalculate_attributes : Nil
      @attributes.reset_current_to_base
      @attributes.names.each do |attr|
        val = @attributes.base(attr)
        val = apply_op(attr, val, ModifierOp::Add)
        val = apply_op(attr, val, ModifierOp::Multiply)
        val = apply_op(attr, val, ModifierOp::Override)
        @attributes.set_current(attr, val)
      end
    end

    private def apply_op(attr : Symbol, current : Float64, op : ModifierOp) : Float64
      val = current
      @active_effects.each do |active|
        next if active.effect.period > 0.0
        active.effect.modifiers.each do |mod|
          next unless mod.attribute == attr && mod.op == op
          active.stacks.times do
            val = case op
                  in .add?      then val + mod.magnitude
                  in .multiply? then val * mod.magnitude
                  in .override? then mod.magnitude
                  end
          end
        end
      end
      val
    end
  end

  # ECS component binding an `AbilitySystem` to an entity.
  struct AbilityComponent < Garnet::Component
    getter system : AbilitySystem

    def initialize(@system : AbilitySystem = AbilitySystem.new)
    end
  end
end
