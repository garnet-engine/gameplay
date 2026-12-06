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

    def bounds(name : Symbol) : {Float64, Float64}
      attr = @values[name]? || raise KeyError.new("Unknown attribute #{name}")
      {attr.min, attr.max}
    end

    def each(& : Symbol, AttributeValue ->) : Nil
      @values.each { |name, val| yield name, val }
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

  # Network execution authority policy for a `GameplayAbility`.
  enum NetExecutionPolicy
    # Runs immediately on the owning client under a speculative `PredictionKey`
    # and is confirmed or rolled back when the authoritative server responds.
    LocalPredicted
    # Must only execute on the authoritative server; clients send an activation
    # request and wait for replicated effects/state.
    ServerOnly
    # Runs only on the local peer without network replication (e.g. local UI/VFX).
    LocalOnly
  end

  # Lookup table mapping `GameplayEffect#id` to its `GameplayEffect` definition
  # so compact network snapshots only transmit effect IDs and timers.
  class GameplayEffectRegistry
    @effects = {} of String => GameplayEffect

    def register(effect : GameplayEffect) : self
      @effects[effect.id] = effect
      self
    end

    def []?(id : String) : GameplayEffect?
      @effects[id]?
    end

    def [](id : String) : GameplayEffect
      @effects[id]? || raise KeyError.new("Unknown GameplayEffect #{id.inspect}")
    end

    def has?(id : String) : Bool
      @effects.has_key?(id)
    end

    def ids : Array(String)
      @effects.keys
    end
  end

  # Active runtime instance of a non-instant `GameplayEffect`.
  class ActiveEffect
    getter effect : GameplayEffect
    property remaining : Float64
    property period_timer : Float64
    property stacks : Int32 = 1
    # Non-zero when applied speculatively on a client awaiting server confirmation.
    property prediction_key : UInt32 = 0_u32

    def initialize(@effect : GameplayEffect, *, @prediction_key : UInt32 = 0_u32)
      @remaining = @effect.duration
      @period_timer = @effect.period
    end

    def predicted? : Bool
      @prediction_key != 0_u32
    end

    def expired? : Bool
      @effect.policy.duration? && @remaining <= 0.0
    end
  end

  # Tag-gated gameplay ability with optional cooldown, cost, and network policy.
  class GameplayAbility
    getter id : String
    getter required_tags : Array(GameplayTag)
    getter blocked_tags : Array(GameplayTag)
    getter cooldown : Float64
    getter cost : AttributeModifier?
    getter net_execution_policy : NetExecutionPolicy
    getter on_activate : Proc(AbilitySystem, Nil)

    def initialize(
      @id : String,
      *,
      required_tags : Enumerable(GameplayTag | String) = [] of GameplayTag,
      blocked_tags : Enumerable(GameplayTag | String) = [] of GameplayTag,
      @cooldown : Float64 = 0.0,
      @cost : AttributeModifier? = nil,
      @net_execution_policy : NetExecutionPolicy = NetExecutionPolicy::LocalPredicted,
      &@on_activate : AbilitySystem -> Nil
    )
      @required_tags = required_tags.map { |tag| tag.is_a?(GameplayTag) ? tag : GameplayTag.new(tag) }.to_a
      @blocked_tags = blocked_tags.map { |tag| tag.is_a?(GameplayTag) ? tag : GameplayTag.new(tag) }.to_a
    end
  end

  # Per-actor Gameplay Ability System controller managing attributes, tags, active effects,
  # periodic ticks, cooldowns, and ability activation.
  class AbilitySystem
    private class PredictionRecord
      getter key : UInt32
      getter base_snapshots = {} of Symbol => Float64
      getter cooldown_snapshots = {} of String => Float64?
      getter loose_tags = [] of GameplayTag

      def initialize(@key : UInt32)
      end
    end

    getter attributes = AttributeSet.new
    getter tags = TagContainer.new
    getter active_effects = [] of ActiveEffect
    getter abilities = {} of String => GameplayAbility
    getter active_prediction_key : UInt32 = 0_u32
    property on_attribute_change : Proc(Symbol, Float64, Float64, Nil)?
    property on_effect_applied : Proc(ActiveEffect, Nil)?
    property on_effect_removed : Proc(ActiveEffect, Nil)?
    @cooldowns = {} of String => Float64
    @predictions = {} of UInt32 => PredictionRecord

    def grant_ability(ability : GameplayAbility) : self
      @abilities[ability.id] = ability
      self
    end

    def cooldown_remaining(ability_id : String) : Float64
      @cooldowns.fetch(ability_id, 0.0)
    end

    # Returns a copy of all active cooldowns (`ability_id => remaining seconds`).
    def cooldowns_snapshot : Hash(String, Float64)
      @cooldowns.dup
    end

    # Returns all currently unconfirmed speculative prediction keys.
    def pending_prediction_keys : Array(UInt32)
      @predictions.keys.sort!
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
      execute_activation(ability, 0_u32)
      true
    end

    # Speculatively activates a `LocalPredicted` or `LocalOnly` ability under
    # *prediction_key* (> 0). All attribute costs, cooldowns, loose tags, and
    # effects applied during activation are tagged with *prediction_key* so
    # `#confirm_prediction` commits them or `#reject_prediction` cleanly rolls
    # them back when the server responds.
    def try_activate_predicted(ability_id : String, prediction_key : UInt32) : Bool
      raise ArgumentError.new("prediction_key must be > 0") if prediction_key == 0_u32
      ability = @abilities[ability_id]? || return false
      return false if ability.net_execution_policy.server_only?
      return false unless can_activate?(ability_id)

      @predictions[prediction_key] ||= PredictionRecord.new(prediction_key)
      prev_key = @active_prediction_key
      @active_prediction_key = prediction_key
      begin
        execute_activation(ability, prediction_key)
      ensure
        @active_prediction_key = prev_key
      end
      true
    end

    # Adds a loose gameplay tag, recording it under *prediction_key* (or
    # `#active_prediction_key`) so speculative tags roll back cleanly on reject.
    def add_predicted_tag(tag : GameplayTag | String, prediction_key : UInt32 = @active_prediction_key) : Nil
      gt = tag.is_a?(GameplayTag) ? tag : GameplayTag.new(tag)
      @tags.add(gt)
      if prediction_key != 0_u32
        rec = (@predictions[prediction_key] ||= PredictionRecord.new(prediction_key))
        rec.loose_tags << gt
      end
    end

    # Confirms speculative state under *prediction_key*, promoting its effects,
    # tags, attribute changes, and cooldowns to authoritative state.
    def confirm_prediction(prediction_key : UInt32) : Bool
      had_record = !@predictions.delete(prediction_key).nil?
      promoted = false
      @active_effects.each do |active|
        if active.prediction_key == prediction_key
          active.prediction_key = 0_u32
          promoted = true
        end
      end
      had_record || promoted
    end

    # Rolls back all speculative effects, loose tags, cooldowns, and instant
    # base attribute modifications recorded under *prediction_key*.
    def reject_prediction(prediction_key : UInt32) : Bool
      rec = @predictions.delete(prediction_key)
      removed_any = false
      @active_effects.reject! do |active|
        if active.prediction_key == prediction_key
          active.effect.granted_tags.each { |tag| @tags.remove(tag) }
          @on_effect_removed.try(&.call(active))
          removed_any = true
          true
        else
          false
        end
      end
      if rec
        rec.loose_tags.each { |tag| @tags.remove(tag) }
        rec.cooldown_snapshots.each do |ability_id, prev_cd|
          if prev_cd
            @cooldowns[ability_id] = prev_cd
          else
            @cooldowns.delete(ability_id)
          end
        end
        rec.base_snapshots.each do |attr, prev_base|
          @attributes.set_base(attr, prev_base) if @attributes.has?(attr)
        end
        recalculate_attributes
        return true
      end
      recalculate_attributes if removed_any
      removed_any
    end

    def apply_effect(effect : GameplayEffect, *, prediction_key : UInt32 = @active_prediction_key) : Nil
      if effect.policy.instant?
        effect.modifiers.each { |mod| apply_instant_modifier(mod, prediction_key) }
        return
      end
      if prediction_key == 0_u32 && (existing = @active_effects.find { |active| active.effect.id == effect.id && !active.predicted? })
        existing.stacks = {existing.stacks + 1, effect.max_stacks}.min
        existing.remaining = effect.duration if effect.policy.duration?
      elsif prediction_key != 0_u32 && (existing = @active_effects.find { |active| active.effect.id == effect.id && active.prediction_key == prediction_key })
        existing.stacks = {existing.stacks + 1, effect.max_stacks}.min
        existing.remaining = effect.duration if effect.policy.duration?
      else
        active = ActiveEffect.new(effect, prediction_key: prediction_key)
        @active_effects << active
        effect.granted_tags.each { |tag| @tags.add(tag) }
        @on_effect_applied.try(&.call(active))
      end
      recalculate_attributes
    end

    def remove_effect(effect_id : String) : Bool
      removed = false
      @active_effects.reject! do |active|
        if active.effect.id == effect_id
          active.effect.granted_tags.each { |tag| @tags.remove(tag) }
          @on_effect_removed.try(&.call(active))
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

    private def execute_activation(ability : GameplayAbility, prediction_key : UInt32) : Nil
      if cost = ability.cost
        apply_instant_modifier(cost, prediction_key)
      end
      if ability.cooldown > 0.0
        if prediction_key != 0_u32
          rec = (@predictions[prediction_key] ||= PredictionRecord.new(prediction_key))
          rec.cooldown_snapshots[ability.id] = @cooldowns[ability.id]? unless rec.cooldown_snapshots.has_key?(ability.id)
        end
        @cooldowns[ability.id] = ability.cooldown
      end
      ability.on_activate.call(self)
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
              active.effect.modifiers.each { |mod| apply_instant_modifier(mod, active.prediction_key) }
            end
          end
        end
      end
      @active_effects.reject! do |active|
        if active.expired?
          active.effect.granted_tags.each { |tag| @tags.remove(tag) }
          @on_effect_removed.try(&.call(active))
          changed = true
          true
        else
          false
        end
      end
      recalculate_attributes if changed
    end

    private def apply_instant_modifier(mod : AttributeModifier, prediction_key : UInt32 = 0_u32) : Nil
      return unless @attributes.has?(mod.attribute)
      prev_values = snapshot_current_attributes
      cur = @attributes.base(mod.attribute)
      if prediction_key != 0_u32
        rec = (@predictions[prediction_key] ||= PredictionRecord.new(prediction_key))
        rec.base_snapshots[mod.attribute] = cur unless rec.base_snapshots.has_key?(mod.attribute)
      end
      updated = case mod.op
                in .add?      then cur + mod.magnitude
                in .multiply? then cur * mod.magnitude
                in .override? then mod.magnitude
                end
      @attributes.set_base(mod.attribute, updated)
      recalculate_attributes(prev_values)
    end

    private def snapshot_current_attributes : Hash(Symbol, Float64)?
      return unless @on_attribute_change
      @attributes.names.to_h { |name| {name, @attributes[name]} }
    end

    private def recalculate_attributes(prev_values : Hash(Symbol, Float64)? = snapshot_current_attributes) : Nil
      @attributes.reset_current_to_base
      @attributes.names.each do |attr|
        val = @attributes.base(attr)
        val = apply_op(attr, val, ModifierOp::Add)
        val = apply_op(attr, val, ModifierOp::Multiply)
        val = apply_op(attr, val, ModifierOp::Override)
        @attributes.set_current(attr, val)
      end
      if (cb = @on_attribute_change) && prev_values
        prev_values.each do |attr, old_val|
          new_val = @attributes[attr]
          cb.call(attr, old_val, new_val) if new_val != old_val
        end
      end
    end

    # :nodoc:
    def reset_for_restore : Nil
      @active_effects.clear
      @cooldowns.clear
      @predictions.clear
      @tags = TagContainer.new
    end

    # :nodoc:
    def set_cooldown_raw(ability_id : String, remaining : Float64) : Nil
      @cooldowns[ability_id] = remaining if remaining > 0.0
    end

    # :nodoc:
    def attach_restored_effect(active : ActiveEffect) : Nil
      @active_effects << active
    end

    # :nodoc:
    def refresh_attributes : Nil
      recalculate_attributes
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
