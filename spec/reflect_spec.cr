require "spec"
require "../src/garnet-gameplay"

@[Garnet::Reflect::Type(id: "spec.status_holder", role: :component)]
struct SpecStatusHolder
  include Garnet::Reflect::Object

  @[Garnet::Reflect::Field(save: true)]
  getter primary_tag : Garnet::Gameplay::GameplayTag = Garnet::Gameplay::GameplayTag.new("Unit.Hero")

  @[Garnet::Reflect::Field(save: true)]
  getter tags : Garnet::Gameplay::TagContainer = Garnet::Gameplay::TagContainer.new

  @[Garnet::Reflect::Field]
  getter immunity : Garnet::Gameplay::TagQuery = Garnet::Gameplay::TagQuery.none(["Status.Stun"])

  @[Garnet::Reflect::Field(animate: true, save: true)]
  getter stamina : Garnet::Gameplay::AttributeValue = Garnet::Gameplay::AttributeValue.new(100.0)

  def initialize(
    @primary_tag : Garnet::Gameplay::GameplayTag = Garnet::Gameplay::GameplayTag.new("Unit.Hero"),
    @tags : Garnet::Gameplay::TagContainer = Garnet::Gameplay::TagContainer.new,
    @immunity : Garnet::Gameplay::TagQuery = Garnet::Gameplay::TagQuery.none(["Status.Stun"]),
    @stamina : Garnet::Gameplay::AttributeValue = Garnet::Gameplay::AttributeValue.new(100.0),
  )
  end
end

describe "Garnet::Gameplay::Reflect" do
  it "round-trips GameplayTag, ref-counted TagContainer, TagQuery, and unbounded AttributeValue" do
    info = SpecStatusHolder.reflect_type_info
    (info.field?("primary_tag") || raise "missing").kind.should eq(Garnet::Reflect::FieldKind::GameplayTag)
    (info.field?("tags") || raise "missing").kind.should eq(Garnet::Reflect::FieldKind::TagContainer)

    tags = Garnet::Gameplay::TagContainer.new(["Status.Burn", "Status.Burn", "Buff.Haste"])
    holder = SpecStatusHolder.new(
      primary_tag: Garnet::Gameplay::GameplayTag.new("Unit.Boss.Dragon"),
      tags: tags,
      immunity: Garnet::Gameplay::TagQuery.any(["Status.Burn", "Status.Freeze"]),
      stamina: Garnet::Gameplay::AttributeValue.new(80.0, current: 45.0)
    )

    from_json = SpecStatusHolder.reflect_from_json(holder.reflect_to_json)
    from_json.primary_tag.should eq(holder.primary_tag)
    from_json.tags.count("Status.Burn").should eq(2)
    from_json.tags.count("Buff.Haste").should eq(1)
    from_json.immunity.kind.should eq(Garnet::Gameplay::TagQueryKind::Any)
    from_json.stamina.base.should eq(80.0)
    from_json.stamina.current.should eq(45.0)
    from_json.stamina.min.should eq(-Float64::INFINITY)
    from_json.stamina.max.should eq(Float64::INFINITY)

    writer = Garnet::Reflect::BinaryWriter.new
    holder.reflect_write_binary(writer)
    from_bin = SpecStatusHolder.reflect_read_binary(Garnet::Reflect::BinaryReader.new(writer.to_slice))
    from_bin.tags.should eq(holder.tags)
    from_bin.stamina.should eq(holder.stamina)
  end

  it "reflects GameMode and GameState as ECS resources" do
    world = Garnet::World.new
    world.add_plugin(Garnet::Gameplay::Plugin.new(Garnet::Gameplay::GameMode.new("arena", 8, 5.0)))

    mode_slot = world.resource_slot?("gameplay.game_mode") || raise "missing mode slot"
    state_slot = world.resource_slot?("gameplay.game_state") || raise "missing state slot"

    mode_slot.reflect_apply_json(JSON::PullParser.new(%({"max_players":12}))).should be_true
    world.resource(Garnet::Gameplay::GameMode).max_players.should eq(12)

    state_slot.reflect_apply_json(JSON::PullParser.new(%({"phase":"in_progress","elapsed":42.5}))).should be_true
    state = world.resource(Garnet::Gameplay::GameState)
    state.phase.should eq(Garnet::Gameplay::MatchPhase::InProgress)
    state.elapsed.should eq(42.5)
  end
end
