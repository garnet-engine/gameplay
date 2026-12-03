require "spec"
require "../src/garnet-gameplay"

describe "Garnet::Gameplay tags, abilities and possession (W2)" do
  it "matches hierarchical GameplayTags and evaluates TagQueries" do
    tags = Garnet::Gameplay::TagContainer.new(["Status.Debuff.Burn", "State.Airborne"])
    tags.has?("Status").should be_true
    tags.has?("Status.Debuff").should be_true
    tags.has?("Status.Debuff.Burn").should be_true
    tags.has?("Status.Buff").should be_false
    tags.has_exact?("Status.Debuff").should be_false

    q_all = Garnet::Gameplay::TagQuery.all(["Status.Debuff", "State.Airborne"])
    q_any = Garnet::Gameplay::TagQuery.any(["Status.Buff", "State.Airborne"])
    q_none = Garnet::Gameplay::TagQuery.none(["Status.Stunned"])
    q_all.matches?(tags).should be_true
    q_any.matches?(tags).should be_true
    q_none.matches?(tags).should be_true

    q_roundtrip = Garnet::Gameplay::TagQuery.from_json(q_any.to_json)
    q_roundtrip.matches?(tags).should be_true

    tags.add("Status.Debuff.Burn")
    tags.remove("Status.Debuff.Burn")
    tags.has_exact?("Status.Debuff.Burn").should be_true # ref-counted
    tags.remove("Status.Debuff.Burn")
    tags.has_exact?("Status.Debuff.Burn").should be_false

    restored = Garnet::Gameplay::TagContainer.from_json(tags.to_json)
    restored.has?("State.Airborne").should be_true
  end

  it "enforces blocked/required tags, stacking, infinite effects, and cost checks" do
    asc = Garnet::Gameplay::AbilitySystem.new
    asc.attributes.define(:mana, 15.0, min: 0.0, max: 100.0)
    asc.attributes.define(:armor, 10.0)

    fired = 0
    asc.grant_ability(Garnet::Gameplay::GameplayAbility.new(
      "dash",
      required_tags: ["State.Grounded"],
      blocked_tags: ["Status.Rooted"],
      cost: Garnet::Gameplay::AttributeModifier.new(:mana, Garnet::Gameplay::ModifierOp::Add, -20.0)
    ) { fired += 1 })

    asc.try_activate("dash").should be_false # missing required tag
    asc.tags.add("State.Grounded")
    asc.try_activate("dash").should be_false # insufficient mana (15 < 20)
    asc.attributes.set_base(:mana, 40.0)

    root = Garnet::Gameplay::GameplayEffect.new(
      "root",
      Garnet::Gameplay::EffectPolicy::Infinite,
      granted_tags: ["Status.Rooted.Vine"]
    )
    asc.apply_effect(root)
    asc.try_activate("dash").should be_false # blocked by ancestor tag Status.Rooted
    asc.remove_effect("root").should be_true
    asc.try_activate("dash").should be_true
    fired.should eq(1)

    fortify = Garnet::Gameplay::GameplayEffect.new(
      "fortify",
      Garnet::Gameplay::EffectPolicy::Infinite,
      max_stacks: 3,
      modifiers: [Garnet::Gameplay::AttributeModifier.new(:armor, Garnet::Gameplay::ModifierOp::Add, 5.0)]
    )
    4.times { asc.apply_effect(fortify) }
    asc.attributes[:armor].should be_close(25.0, 1e-6) # capped at 3 stacks
  end

  it "runs GameplayEffects, periodic damage, buffs, cooldowns and tag-gated abilities" do
    world = Garnet::World.new
    world.add_plugin(Garnet::Gameplay::Plugin.new)
    world.resource(Garnet::Gameplay::GameState).phase = Garnet::Gameplay::MatchPhase::InProgress

    asc = Garnet::Gameplay::AbilitySystem.new
    asc.attributes.define(:health, 100.0, min: 0.0, max: 100.0)
    asc.attributes.define(:mana, 50.0, min: 0.0, max: 100.0)
    asc.attributes.define(:damage, 10.0)

    fired = 0
    fireball = Garnet::Gameplay::GameplayAbility.new(
      "fireball",
      blocked_tags: ["Status.Silenced"],
      cooldown: 2.0,
      cost: Garnet::Gameplay::AttributeModifier.new(:mana, Garnet::Gameplay::ModifierOp::Add, -20.0)
    ) { fired += 1 }
    asc.grant_ability(fireball)

    # Duration buff doubles damage for 1s and grants tag
    buff = Garnet::Gameplay::GameplayEffect.new(
      "enrage",
      Garnet::Gameplay::EffectPolicy::Duration,
      duration: 1.0,
      modifiers: [Garnet::Gameplay::AttributeModifier.new(:damage, Garnet::Gameplay::ModifierOp::Multiply, 2.0)],
      granted_tags: ["Status.Buff.Enraged"]
    )
    asc.apply_effect(buff)
    asc.attributes[:damage].should be_close(20.0, 1e-6)
    asc.tags.has?("Status.Buff").should be_true

    # Periodic burn deals 5 damage every 0.5s for 1.5s
    burn = Garnet::Gameplay::GameplayEffect.new(
      "burn",
      Garnet::Gameplay::EffectPolicy::Duration,
      duration: 1.5,
      period: 0.5,
      modifiers: [Garnet::Gameplay::AttributeModifier.new(:health, Garnet::Gameplay::ModifierOp::Add, -5.0)],
      granted_tags: ["Status.Debuff.Burn"]
    )
    asc.apply_effect(burn)

    asc.try_activate("fireball").should be_true
    fired.should eq(1)
    asc.attributes[:mana].should be_close(30.0, 1e-6)
    asc.try_activate("fireball").should be_false # on cooldown

    world.spawn(Garnet::Gameplay::AbilityComponent.new(asc))
    world.schedule.run(Garnet::Schedule::Phase::Update, 1.1_f32)
    asc.attributes[:damage].should be_close(10.0, 1e-6) # enrage expired
    asc.tags.has?("Status.Buff.Enraged").should be_false
    asc.attributes[:health].should be_close(90.0, 1e-6) # 2 burn ticks at 0.5s and 1.0s

    world.schedule.run(Garnet::Schedule::Phase::Update, 1.0_f32)
    asc.try_activate("fireball").should be_true # cooldown elapsed
    fired.should eq(2)
  end

  it "possesses and unpossesses pawns cleanly with events" do
    world = Garnet::World.new
    world.add_plugin(Garnet::Gameplay::Plugin.new)
    controller = world.spawn(
      Garnet::Gameplay::PlayerController.new(1),
      Garnet::Gameplay::PlayerState.new(1, "Koa")
    )
    pawn_a = world.spawn(Garnet::Gameplay::Pawn.new)
    pawn_b = world.spawn(Garnet::Gameplay::Pawn.new)

    Garnet::Gameplay.possess(world, controller, pawn_a)
    world.get?(controller, Garnet::Gameplay::PlayerController).try(&.pawn).should eq(pawn_a.handle)
    world.get?(pawn_a, Garnet::Gameplay::Pawn).try(&.controller).should eq(controller.handle)

    Garnet::Gameplay.possess(world, controller, pawn_b)
    world.get?(pawn_a, Garnet::Gameplay::Pawn).try(&.controller).should be_nil
    world.get?(controller, Garnet::Gameplay::PlayerController).try(&.pawn).should eq(pawn_b.handle)

    Garnet::Gameplay.unpossess(world, controller)
    world.get?(controller, Garnet::Gameplay::PlayerController).try(&.pawn).should be_nil
  end
end
