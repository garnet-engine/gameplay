# garnet-gameplay

Gameplay framework shard for Garnet:

- **Gameplay Tags (`GameplayTag`, `TagContainer`, `TagQuery`):** hierarchical dotted tags (`Status.Debuff.Burn`) with parent matching, ref-counted stacking, boolean queries, and JSON serialization.
- **Gameplay Abilities (`AttributeSet`, `GameplayEffect`, `GameplayAbility`, `AbilitySystem`, `AbilityComponent`):** bounded base/current attributes, instant/duration/infinite/periodic effects with stacking, tag-gated abilities with cooldowns and attribute costs.
- **Match & Possession (`GameMode`, `GameState`, `PlayerState`, `PlayerController`, `Pawn`, `Plugin`):** clean controller/pawn possession lifecycle with `Possessed`/`Unpossessed` ECS events.

## Verification

```sh
crystal spec
```
