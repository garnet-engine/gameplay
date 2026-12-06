require "spec"
require "../src/garnet-gameplay"

describe "Garnet::Gameplay networked GAS snapshots & speculative prediction" do
  it "speculatively predicts abilities under a PredictionKey and rolls back cleanly on reject" do
    asc = Garnet::Gameplay::AbilitySystem.new
    asc.attributes.define(:mana, 100.0, min: 0.0, max: 100.0)
    asc.attributes.define(:speed, 10.0, min: 0.0, max: 100.0)

    haste = Garnet::Gameplay::GameplayEffect.new(
      "haste",
      Garnet::Gameplay::EffectPolicy::Duration,
      duration: 5.0,
      modifiers: [Garnet::Gameplay::AttributeModifier.new(:speed, Garnet::Gameplay::ModifierOp::Multiply, 2.0)],
      granted_tags: ["Status.Buff.Haste"]
    )

    sprint = Garnet::Gameplay::GameplayAbility.new(
      "sprint",
      cooldown: 4.0,
      cost: Garnet::Gameplay::AttributeModifier.new(:mana, Garnet::Gameplay::ModifierOp::Add, -25.0),
      net_execution_policy: Garnet::Gameplay::NetExecutionPolicy::LocalPredicted
    ) do |system|
      system.apply_effect(haste)
      system.add_predicted_tag("State.Sprinting")
    end

    server_nuke = Garnet::Gameplay::GameplayAbility.new(
      "server_nuke",
      net_execution_policy: Garnet::Gameplay::NetExecutionPolicy::ServerOnly
    ) { |_| }

    asc.grant_ability(sprint)
    asc.grant_ability(server_nuke)

    # ServerOnly ability cannot be speculatively predicted on client
    asc.try_activate_predicted("server_nuke", 1_u32).should be_false

    # Speculatively activate sprint under PredictionKey 10
    asc.try_activate_predicted("sprint", 10_u32).should be_true
    asc.attributes[:mana].should be_close(75.0, 1e-6)
    asc.attributes[:speed].should be_close(20.0, 1e-6)
    asc.cooldown_remaining("sprint").should be_close(4.0, 1e-6)
    asc.tags.has?("Status.Buff.Haste").should be_true
    asc.tags.has?("State.Sprinting").should be_true
    asc.pending_prediction_keys.should eq([10_u32])

    # Server rejects prediction 10 -> complete clean rollback!
    asc.reject_prediction(10_u32).should be_true
    asc.attributes[:mana].should be_close(100.0, 1e-6)
    asc.attributes[:speed].should be_close(10.0, 1e-6)
    asc.cooldown_remaining("sprint").should be_close(0.0, 1e-6)
    asc.tags.has?("Status.Buff.Haste").should be_false
    asc.tags.has?("State.Sprinting").should be_false
    asc.active_effects.should be_empty
    asc.pending_prediction_keys.should be_empty

    # Activate again under key 11 and confirm -> stays authoritative!
    asc.try_activate_predicted("sprint", 11_u32).should be_true
    asc.confirm_prediction(11_u32).should be_true
    asc.pending_prediction_keys.should be_empty
    asc.active_effects.size.should eq(1)
    asc.active_effects.first.predicted?.should be_false
    asc.attributes[:speed].should be_close(20.0, 1e-6)
  end

  it "serializes and restores AbilitySnapshot in compact binary via GameplayEffectRegistry" do
    effects = Garnet::Gameplay::GameplayEffectRegistry.new
    shield_buff = Garnet::Gameplay::GameplayEffect.new(
      "iron_skin",
      Garnet::Gameplay::EffectPolicy::Duration,
      duration: 8.0,
      max_stacks: 3,
      modifiers: [Garnet::Gameplay::AttributeModifier.new(:armor, Garnet::Gameplay::ModifierOp::Add, 15.0)],
      granted_tags: ["Status.Buff.IronSkin"]
    )
    effects.register(shield_buff)

    server_asc = Garnet::Gameplay::AbilitySystem.new
    server_asc.attributes.define(:health, 80.0, min: 0.0, max: 100.0)
    server_asc.attributes.define(:armor, 10.0, min: 0.0, max: 200.0)
    server_asc.tags.add("Faction.Hero")
    server_asc.grant_ability(Garnet::Gameplay::GameplayAbility.new("block", cooldown: 3.0) { |_| })
    server_asc.try_activate("block").should be_true
    server_asc.apply_effect(shield_buff)
    server_asc.apply_effect(shield_buff)
    server_asc.tick(1.5)

    bytes = server_asc.snapshot.to_binary
    decoded = Garnet::Gameplay::AbilitySnapshot.from_binary(bytes)

    client_asc = Garnet::Gameplay::AbilitySystem.new
    client_asc.attributes.define(:health, 100.0, min: 0.0, max: 100.0)
    client_asc.attributes.define(:armor, 10.0, min: 0.0, max: 200.0)
    client_asc.restore(decoded, effects)

    client_asc.attributes[:health].should be_close(80.0, 1e-6)
    client_asc.attributes[:armor].should be_close(40.0, 1e-6) # 10 + 2 * 15
    client_asc.tags.has?("Faction.Hero").should be_true
    client_asc.tags.has?("Status.Buff.IronSkin").should be_true
    client_asc.cooldown_remaining("block").should be_close(1.5, 1e-6)
    client_asc.active_effects.size.should eq(1)
    client_asc.active_effects.first.stacks.should eq(2)
    client_asc.active_effects.first.remaining.should be_close(6.5, 1e-6)
  end

  it "supports deterministic FixedUpdate ticking and reactive callbacks" do
    world = Garnet::World.new(fixed_seconds: 0.1_f32)
    world.add_plugin(Garnet::Gameplay::Plugin.new(tick_phase: Garnet::Schedule::Phase::FixedUpdate))
    world.resource(Garnet::Gameplay::GameState).phase = Garnet::Gameplay::MatchPhase::InProgress

    attr_events = [] of {Symbol, Float64, Float64}
    asc = Garnet::Gameplay::AbilitySystem.new
    asc.attributes.define(:health, 100.0, min: 0.0, max: 100.0)
    asc.on_attribute_change = ->(name : Symbol, old_val : Float64, new_val : Float64) do
      attr_events << {name, old_val, new_val}
      nil
    end

    poison = Garnet::Gameplay::GameplayEffect.new(
      "poison",
      Garnet::Gameplay::EffectPolicy::Duration,
      duration: 0.25,
      period: 0.1,
      modifiers: [Garnet::Gameplay::AttributeModifier.new(:health, Garnet::Gameplay::ModifierOp::Add, -10.0)]
    )
    asc.apply_effect(poison)
    world.spawn(Garnet::Gameplay::AbilityComponent.new(asc))

    world.frame(0.25_f32) # runs exactly 2 fixed ticks of 0.1s each
    asc.attributes[:health].should be_close(80.0, 1e-6)
    attr_events.size.should eq(2)
    world.resource(Garnet::Gameplay::GameState).elapsed.should be_close(0.2, 1e-5)
  end
end
