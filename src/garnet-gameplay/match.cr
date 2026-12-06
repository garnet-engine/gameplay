require "garnet-ecs"
require "./abilities"

module Garnet::Gameplay
  # Match phase lifecycle state tracked by `GameState`.
  enum MatchPhase
    WaitingToStart
    InProgress
    PostMatch
  end

  # Match rules resource describing mode name and respawn/team configuration.
  @[Garnet::Reflect::Type(id: "gameplay.game_mode", role: :resource, category: "Gameplay")]
  class GameMode
    include Garnet::Reflect::Object

    @[Garnet::Reflect::Field(save: true, replicate: true)]
    property name : String
    @[Garnet::Reflect::Field(min: 1, save: true, replicate: true)]
    property max_players : Int32
    @[Garnet::Reflect::Field(min: 0, units: "s", save: true, replicate: true)]
    property respawn_delay : Float64

    def initialize(@name : String = "default", @max_players : Int32 = 4, @respawn_delay : Float64 = 3.0)
    end
  end

  # Replicable match state resource (phase, elapsed time, scores).
  @[Garnet::Reflect::Type(id: "gameplay.game_state", role: :resource, category: "Gameplay")]
  class GameState
    include Garnet::Reflect::Object

    @[Garnet::Reflect::Field(save: true, replicate: true)]
    property phase : MatchPhase = MatchPhase::WaitingToStart
    @[Garnet::Reflect::Field(min: 0, units: "s", save: true, replicate: true, animate: true)]
    property elapsed : Float64 = 0.0
    getter scores = {} of Int32 => Int32

    def initialize(@phase : MatchPhase = MatchPhase::WaitingToStart, @elapsed : Float64 = 0.0)
    end

    def add_score(player_id : Int32, delta : Int32) : Int32
      updated = @scores.fetch(player_id, 0) + delta
      @scores[player_id] = updated
      updated
    end
  end

  # Per-player persistent score/identity component.
  @[Garnet::Reflect::Type(id: "gameplay.player_state", role: :component, category: "Gameplay")]
  struct PlayerState < Garnet::Component
    include Garnet::Reflect::Object

    @[Garnet::Reflect::Field(save: true, replicate: true)]
    getter player_id : Int32
    @[Garnet::Reflect::Field(save: true, replicate: true)]
    getter display_name : String
    @[Garnet::Reflect::Field(save: true, replicate: true)]
    getter team : Int32

    def initialize(@player_id : Int32, @display_name : String = "Player", @team : Int32 = 0)
    end
  end

  # Controller component decoupling player/AI intent from the currently possessed pawn entity.
  @[Garnet::Reflect::Type(id: "gameplay.player_controller", role: :component, category: "Gameplay")]
  struct PlayerController < Garnet::Component
    include Garnet::Reflect::Object

    @[Garnet::Reflect::Field(save: true, replicate: true)]
    getter player_id : Int32
    @[Garnet::Reflect::Field(replicate: true)]
    getter pawn : Garnet::EntityHandle?

    def initialize(@player_id : Int32, @pawn : Garnet::EntityHandle? = nil)
    end
  end

  # Possessable actor component tracking its owning controller handle.
  @[Garnet::Reflect::Type(id: "gameplay.pawn", role: :component, category: "Gameplay")]
  struct Pawn < Garnet::Component
    include Garnet::Reflect::Object

    @[Garnet::Reflect::Field(replicate: true)]
    getter controller : Garnet::EntityHandle?

    def initialize(@controller : Garnet::EntityHandle? = nil)
    end
  end

  # Emitted whenever a controller possesses a pawn.
  record Possessed, controller : Garnet::EntityHandle, pawn : Garnet::EntityHandle

  # Emitted whenever a controller unpossesses a pawn.
  record Unpossessed, controller : Garnet::EntityHandle, pawn : Garnet::EntityHandle

  # Possesses *pawn* with *controller*, releasing any previous pawn or controller link cleanly.
  def self.possess(world : Garnet::World, controller : Garnet::Entity, pawn : Garnet::Entity) : Nil
    unpossess(world, controller)
    if existing_ctrl = world.get?(pawn, Pawn).try(&.controller).try(&.resolve?(world))
      unpossess(world, existing_ctrl)
    end
    ctrl = world.get?(controller, PlayerController) || raise ArgumentError.new("Controller entity lacks PlayerController")
    controller << PlayerController.new(ctrl.player_id, pawn.handle)
    pawn << Pawn.new(controller.handle)
    world.emit(Possessed.new(controller.handle, pawn.handle))
  end

  # Detaches *controller* from its currently possessed pawn, if any.
  def self.unpossess(world : Garnet::World, controller : Garnet::Entity) : Nil
    ctrl = world.get?(controller, PlayerController)
    return unless ctrl
    pawn_handle = ctrl.pawn
    return unless pawn_handle
    controller << PlayerController.new(ctrl.player_id, nil)
    if pawn = pawn_handle.resolve?(world)
      pawn << Pawn.new(nil)
    end
    world.emit(Unpossessed.new(controller.handle, pawn_handle))
  end

  # ECS plugin ticking `AbilityComponent` cooldowns/effects and `GameState#elapsed`.
  #
  # Pass `tick_phase: Garnet::Schedule::Phase::FixedUpdate` for deterministic
  # networked fixed-tick ability simulation.
  class Plugin
    include Garnet::Plugin

    getter tick_phase : Garnet::Schedule::Phase

    def initialize(
      @mode : GameMode = GameMode.new,
      *,
      @tick_phase : Garnet::Schedule::Phase = Garnet::Schedule::Phase::Update,
    )
    end

    def build(world : Garnet::World) : Nil
      world.add_resource(@mode)
      world.add_resource(GameState.new)
      world.schedule.add(@tick_phase, name: "gameplay.tick", reads: {AbilityComponent}, writes: {GameState}) do |target, delta|
        state = target.resource_mut(GameState)
        state.elapsed += delta if state.phase.in_progress?
        target.query(AbilityComponent) do |_, comp|
          comp.system.tick(delta)
        end
      end
    end
  end
end
