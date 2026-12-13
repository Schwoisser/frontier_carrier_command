# Factions

Four playable factions, each with its own ships, strengths and weaknesses, in
single-player and multiplayer. Decided 2026-12-04.

The factions are **original**. Each takes a broad archetype (human combined-arms
fleet, feline warrior clans, frail super-scientists, a theocratic alien host) and
nothing more specific: no names, ship designs, characters or lore from any
existing game. Keep it that way when adding names or flavour text.

Code contract: `scripts/data/Factions.gd` (ids, names, roster roles, hull names).

## 1. The four factions

Numbers below are **first-pass targets** relative to the Federation hull of the
same role. Balance is tuned later with the duel tool (§5, F4).

### 1.1 Federation (`FED`) — the baseline

The current player fleet, unchanged. Every existing stat, weapon, ability and
blip is the Federation's.

- **Strengths:** a hull for every role; guided missiles and torpedoes; the
  carrier's point-defence curtain; no bad matchup.
- **Weaknesses:** no standout edge; ordnance runs dry (WINCHESTER).
- **Roster:** all ten roles, existing names.

### 1.2 Cave Cats (`CAT`) — ambush brawlers

Pride-clans from a lightless cave world. They close fast, hit hard at knife
range, and break if the fight drags on.

- **Strengths**
  - **Fastest small craft:** speed ×1.15, turn ×1.10.
  - **Claws:** cannons deal ×1.35 damage at ×0.75 range.
  - **Pounce:** a craft that starts an attack run from more than 600 px gets
    speed ×1.5 and damage ×1.5 for 2.5 s. 12 s cooldown per craft. Small craft
    only; it triggers between 600 and 750 px from the target, so the boost is
    not spent before the craft arrives.
  - **Blood scent:** each kill by a wing gives that wing +8 % attack (max +40 %)
    until it docks.
  - **Dark-sight:** reveals cloaked units within 450 px.
- **Weaknesses**
  - Thin hulls: hull points ×0.80 on every ship.
  - Almost no guided weapons: no missiles on small craft; the Maul carries
    short-range unguided rockets instead of torpedoes.
  - Weak point defence: capital anti-fighter and anti-missile fire ×0.6.
  - Short sensors: detect range ×0.80.
  - No gunship, no stealth craft.
- **Roster**

  | Role | Hull | Note |
  |---|---|---|
  | CARRIER | Den Ship | Faster than a Federation carrier, forward-heavy guns, no PD curtain |
  | SCOUT | Whisker | Light interceptor |
  | FIGHTER | Claw | Dogfighter |
  | HEAVY_FIGHTER | Fang | Pounce striker |
  | BOMBER | Maul | Rocket gunboat: must get close |
  | FRIGATE | Prowler | Fast raider |
  | DESTROYER | Ravager | Gun brawler, no long-range salvo |
  | CRUISER | Pride Ship | Broadside brawler |

- **Shape language:** crescents, swept prongs, forward-raked claws.

### 1.3 Lyceum (`LYC`) — glass cannons with the best technology

A collective of physically frail scholars. Few ships, each one precise and
expensive.

- **Strengths**
  - **Lance beams:** every gun is a beam. Range ×1.25, ignores half the
    target's evasion, draws no ammunition (a Lyceum wing never goes WINCHESTER).
  - **Focus:** a beam held on the same target ramps +10 % damage per second, up
    to +50 %. Switching target resets it.
  - **Deep sensors:** detect range ×1.40.
  - **Research:** armory variants and frame mods cost ×0.6; new wings arrive on
    the Current model.
- **Weaknesses**
  - Frail: hull points ×0.75 on every ship.
  - Slow: small-craft speed ×0.88, turn ×0.90.
  - Expensive: wing purchase and refill cost ×1.4.
  - Slow turnaround: rearm and repair time ×1.5.
  - No bomber and no torpedoes: nothing bursts down a capital; it has to be
    burned down with focused beams.
- **Roster**

  | Role | Hull | Note |
  |---|---|---|
  | CARRIER | Archive | Best sensors in the game, weak guns |
  | SCOUT | Lens | Sensor craft |
  | FIGHTER | Prism | Beam fighter |
  | HEAVY_FIGHTER | Lancet | Anti-capital beam striker |
  | GUNSHIP | Mirror | Screen: its beams also shoot down missiles and torpedoes |
  | RECON | Null | Cloaked striker |
  | FRIGATE | Monitor | Point-defence picket |
  | DESTROYER | Theorem | Long beam |
  | CRUISER | Proof | Siege lance |

- **Shape language:** rings, circles, thin precise lines, open centres.

### 1.4 Litany (`LIT`) — shielded host

A theocratic host of client peoples led by a priest caste. Slow, heavy, and
dangerous while its hierarchy stands.

- **Strengths**
  - **Aegis shields:** every ship carries a shield worth 35 % of its hull
    (50 % on capitals and the carrier). Damage hits the shield first. It starts
    recharging after 4 s without damage and refills over 6 s.
  - **Plasma:** guns fire visible bolts, not hitscan shots. Damage ×1.4, and
    ×1.25 more against capitals.
  - **Massive capitals:** hull points ×1.25 on capitals and the carrier.
  - **Zeal:** small craft within 900 px of a friendly Litany capital or
    carrier get +15 % attack.
- **Weaknesses**
  - Bolts are slow and can be dodged: poor against agile craft.
  - A shield that breaks stays down for 10 s before it starts recharging.
  - Missiles and torpedoes deal ×1.5 damage to shields.
  - **Rout:** when a Litany carrier or cruiser dies, its side's small craft
    within 1500 px take −25 % attack for 20 s.
  - Slow small craft: speed ×0.90.
  - No gunship, no stealth craft.
- **Roster**

  | Role | Hull | Note |
  |---|---|---|
  | CARRIER | Reliquary | Heaviest carrier, big shield |
  | SCOUT | Votary | Picket |
  | FIGHTER | Acolyte | Cheap (×0.75 cost), weak (attack ×0.85), shielded |
  | HEAVY_FIGHTER | Penitent | Shielded plasma striker |
  | BOMBER | Censer | Plasma torpedoes |
  | FRIGATE | Verger | Escort |
  | DESTROYER | Deacon | Plasma battery |
  | CRUISER | Basilica | The anchor of the fleet; its death routs |

- **Shape language:** arches, spires, tuning-fork prongs, tall symmetric forms.

## 2. Rules that hold for every faction

- **A hull is a role plus a faction.** A unit keeps its role's `unit_type`
  (order state machine, AI, mission logic) and gains a `faction`. The faction
  changes the hull's name, numbers, weapons, silhouette and traits. Do not fork
  the role logic per faction.
- **A missing role is a gap, not a bug.** The shop, the starting roster, bot
  purchases and NPC hangars only offer roles the faction has.
- **Wing size stays fixed** (5 craft, capitals 1). Bay and escort slots stay
  per role.
- **Colour still means side, not faction.** Fallback blips stay green / teal /
  red by relationship to the viewer; a sprite keeps its faction's colours and
  the game draws the side marker around it (`specs/sprite-assets.md` §3).
  Factions are told apart by silhouette and by the faction tag in panels.
- **The Federation is the regression guard.** With every commander on the
  Federation, behaviour and every existing test stay exactly as they are.
- **Abilities.** A faction hull keeps its role's signature ability unless §1
  says otherwise (Ravager has no Long Lance Salvo; Den Ship has no PD curtain).
- **Enemy NPC rules stay** (enemy wing attack/defence knock-down, perks by
  supply tier, hangar composition by bay weight), applied on top of the faction.

## 3. Where a faction comes from

- **Per commander.** `PlayerState.faction` (and `GameManager.faction` for the
  local commander). Chosen at campaign start, fixed for the campaign.
- **Per side, for NPC fleets.** `WarStateManager.side_factions[side]`: garrison
  fleets, mission enemies, allied NPC capitals and enemy hangars fly their
  side's faction. In a multi-commander campaign it is the faction of the first
  seat on that side.
- **Allies may differ.** Two commanders on one side can fly different factions.
- **Single-player:** the new-campaign screen picks the player's faction and the
  enemy's (default: random among the other three, from the campaign seed).
- **Multiplayer:** each player picks a faction in the lobby; it travels in the
  roster and in the seat (`faction` key). Picks freeze when the host starts
  the match. Bots take their side's first human's faction.
- **A side with no human** (the enemy when all humans share a side, the co-op
  AI team) flies the host's **AI SIDE FACTION** lobby setting
  (`NetManager.ai_side_faction`). The default is RANDOM: a pick from the match
  seed that is never the opposing side's faction. An explicit choice is used
  as given, so a mirror match is possible.
- **Units:** every `TUnit` carries `faction`. Wings carry it on `WingData`.
- **Save:** persisted with the commander registry and the war state. A save
  without it loads as Federation on both sides.
- **Determinism:** `faction` is synchronized state and may be read by the sim.
  Every trait effect runs in `_sim_step`, uses `SimRandom`, and is covered by
  the state hash (shield points, focus ramp, blood-scent stacks, pounce and
  rout timers).

## 4. Architecture

- `scripts/data/Factions.gd` — registry (ids, names, roster, hull names). Exists.
- `scripts/data/factions/<Faction>.gd` — one file per faction: hull stat
  lines, weapon tables, ordnance, costs, trait constants. A faction work
  package edits only its own file here.
- **Lookups go through the faction.** Stats, weapons, ordnance, cost, slot and
  blip lookups take `(role, faction)`. Federation entries resolve to today's
  tables (`WING_STATS`, `ENEMY_STATS`, `Weapons.WEAPONS_TABLE`), unchanged.
- **Trait hooks.** The foundation adds a small fixed set of hook points in the
  sim, and each faction implements only the ones it needs:
  spawn (stat line, shield), outgoing damage, incoming damage, per-tick,
  on-kill, on-death, detection.
- **Ship visuals.** One draw entry point keyed by `(faction, role)`, used by
  the tactical view and the loadout/shop screen (§4.1 "Draw seam"). Ships move
  to image sprites (`specs/sprite-assets.md`); there are no per-faction
  procedural draw files and no per-faction `SPRITES.md` sections. A hull with
  no sprite shows the Federation blip, or a cheap faction placeholder.
- **Off-screen combat** (`AbstractCombat`) weighs fleets by faction so a battle
  resolves about the same with or without a human present.

### 4.1 As built (F0a)

Files:

| File | What it is |
|---|---|
| `scripts/data/Factions.gd` | Registry: ids, names, tags, rosters, hull names. |
| `scripts/data/factions/FactionBase.gd` | Base class of a faction package. Documents the hull-definition shape and every hook. |
| `scripts/data/factions/Federation.gd`, `CaveCats.gd`, `Lyceum.gd`, `Litany.gd` | One package per faction. (Written during F0a, when the three non-Federation files were stubs; F1–F3 filled them in — `842a7e5`.) |
| `scripts/data/FactionHulls.gd` | The one resolver: stats, weapons, ordnance, slots, cost, hull points by `(faction, role)`; role substitution; the handler registry. |
| `scripts/render/ShipVisuals.gd` | The one draw entry point and the visual-key resolver. Also `draw_icon` (wing-panel / shop / loadout list icons) and the `LENGTH_PX` size table. |
| `scripts/render/FxVisuals.gd` | Weapon and effect sprites, plus the per-faction `ENGINE` / `MUZZLE` / `TRACER_TINT` looks (added with the sprite pass, `bb0855b`). Render only. |

Reference all of them with `const X = preload(...)`, never by bare class name.

#### Faction on the data

| Where | Field | Filled from |
|---|---|---|
| `TUnit` | `faction`, `traits`, `fstate`, `cloak_reveal_range` | `UnitFactory.stamp_faction(u, faction)` at every spawn |
| `WingData` | `faction` (saved) | the owning commander, at roster build and at purchase |
| `BattleSpec.CommanderSpec` | `faction` | `PlayerState.faction` |
| `BattleSpec.FleetSpec` | `faction` | `WarStateManager.side_faction(side)` |
| Save (version 12; 11 still loads) | `game.faction`, `war.side_factions`, each wing's and each commander's `faction` | a missing or unknown value loads as Federation |

Which faction a unit gets:

| Unit | Faction |
|---|---|
| Local commander's carrier | `GameManager.faction` |
| Another commander's carrier (battle spec, skirmish match) | that commander's `PlayerState.faction` |
| A commander's wing craft | its `WingData.faction` |
| NPC capitals, both sides (garrison, mission fleets, allied capitals) | `WarStateManager.side_faction(team)` |
| An NPC carrier's hangar wings | the carrier's own `faction` |
| Props (transports, depots, the station, convoys) | their side's faction, `traits` stays null; a resupply transport takes its carrier's |

`BattleSpec.npc_fleets[].faction` is filled for the record. The tactical spawn
reads `WarStateManager.side_faction` directly, which is the same value.

#### Hull definition

A faction hull is a set of **overrides on the Federation hull of the same
role**. `hulls()` returns `{ role: hull_def }`; every key of a `hull_def` is
optional, and an empty one is exactly the Federation hull.

| Key | Meaning |
|---|---|
| `stat_mul` | `{ field: multiplier }` on the role's Federation stat line. Fields: `speed`, `attack_power`, `defense`, `attack_range`, `detect_range`, `patrol_radius`, `accel`, `turn_rate`. One multiplier covers `WING_STATS`, `ENEMY_STATS` and the commander carrier's scalars. |
| `weapons` | Replaces the hardpoint list. An `Array` of weapon rows, a `String` naming a `Weapons.WEAPONS_TABLE` key to borrow, or a `Dictionary` `{ table_key: Array or String }` for a role with several tables (`FRIGATE` wing and `frigate` NPC hull; `PLAYER_CARRIER`, `carrier`, `support_carrier`). |
| `weapon_mul` | `{ weapon kind: { field: multiplier } }`, applied to every hardpoint of that kind after the list is chosen. |
| `ordnance` | `[missiles, ammo, torpedoes]` per craft. |
| `slot_classes` | Armory slot class per hardpoint. Give it whenever `weapons` changes the hardpoint count or order. |
| `cost_mul` | Multiplier on the shop price and on the per-craft refill price. |
| `hull_mul` | Hull-point multiplier. Hull is normalized 0..1 per unit, so it is applied as `hull_damage_mul /= hull_mul`. |
| `cloak_reveal_range` | Pixels inside which this hull sees cloaked enemies. |
| `abstract_mul` | Off-screen strength of this hull against the Federation hull of the same role, used by `AbstractCombat` (`FactionHulls.abstract_mul`). Garrison classes read the `FRIGATE` / `DESTROYER` / `CRUISER` / `CARRIER` roles; a commander's carrier and wings read their own. Default 1.0. Set from the duel tool (§5, F4). |

`defaults()` is a `hull_def` merged under every role of the faction (`stat_mul`
and `weapon_mul` multiply together; any other key is replaced by the role's).
Trait tuning numbers are plain `const`s of the faction file, surfaced through
`trait_constants()`.

`support_carrier` and the NPC `carrier` use the `CARRIER` role's definition.
The shuttle, transports and the station have no roster role and are always the
Federation hull.

#### Missing roles

`Factions.has_role` gates what is offered; `FactionHulls.substitute_role`
decides what flies when a fixed list still has to be filled.

| Site | Rule |
|---|---|
| Shop list (`CampaignCommands.shop_wing_types`) | roles the faction lacks are not listed |
| Purchase (`CampaignCommands.buy_wing`) | refused; `wing_cost` returns -1. Bots buy through the same function (`BotCommander.shop`, per-faction `BUY_WEIGHTS`), so they never pick a missing role. |
| Starting roster, skirmish roster (`GameManager.starting_loadout`) | substituted, or dropped if nothing fits |
| NPC hangar (`_spawn_enemy_hangar`) | substituted, or the slot is skipped (no RNG is consumed for a skipped slot) |

Substitution chains, first rostered entry wins: `BOMBER` and `GUNSHIP` →
`HEAVY_FIGHTER`, `FIGHTER`, `SCOUT`. `RECON` → `SCOUT`, `FIGHTER`.
`HEAVY_FIGHTER` → `FIGHTER`, `SCOUT`. `FIGHTER` → `SCOUT`, `HEAVY_FIGHTER`.
`SCOUT` → `FIGHTER`. Capitals and the carrier are never substituted.

#### Trait hooks

A hook is a method of the faction's package, overriding the no-op in
`FactionBase.gd`. A Federation unit carries `traits == null` and every call
site is `if u.traits != null:`, so the Federation never reaches a hook.
`view` is the `TacticalView`; units are its `TUnit`s.

| Hook | Signature | Called from (the view, or the `scripts/sim/` module the function now lives in) |
|---|---|---|
| spawn | `on_spawn(view, u) -> void` | `_faction_spawned(u)`, the last step of `_spawn_carrier`, `_spawn_match_carrier`, `_spawn_player_craft`, `_new_enemy`, `_new_enemy_wing`, `_new_npc_friendly`. Stats, hull multiplier, weapons and perks are set. |
| weapons built | `on_weapons(view, u) -> void` | end of `_populate_weapons`, on spawn and on every rebuild |
| per tick | `on_tick(view, dt: float) -> void` | `_sim_step`, before the in-system jump block. Once per faction that has spawned a unit in the view (`_active_factions`), not once per unit. |
| outgoing damage | `outgoing_damage(view, attacker, w: Dictionary, defender, dmg: float) -> float` | return of `CombatResolution.roll_damage`: after attack power, pilot skill, weapon multipliers and target bias, before ace-crit and HUNTER |
| incoming damage | `incoming_damage(view, attacker, defender, dmg: float, kind: String) -> float` | `CombatResolution.apply_damage`, after the hull multiplier, just before `hull -= dmg`. `kind` is `cannon`, `missile` or `torpedo`. |
| hit chance | `target_evasion(view, attacker, w: Dictionary, defender, evasion: float) -> float` | `CombatResolution.apply_cannon_damage`, before the hitscan miss roll |
| detection | `on_visibility(view) -> void` | `Fog.update_visibility`, after both sides' sets are rebuilt. Edit them through `view._vis_set_for(team)`. |
| cloak reveal | no code: `cloak_reveal_range` on the hull | `_reveal_cloaked`, at the top of `Fog.update_visibility`. A cloaked opponent in range is held decloaked through `cloak_decloak_until`, so every cloak check agrees. |
| kill | `on_kill(view, attacker, victim) -> void` | `CombatResolution.apply_damage`, kill branch, for the killer's faction |
| death | `on_death(view, victim, attacker) -> void` | `CombatResolution.apply_damage`, kill branch, for the victim's faction; also for each wing that burns in a destroyed carrier's hangar |
| dock | `dock_time(view, u, seconds: float) -> float` | `_dock_time(u, damage)`, used by all four docking sites |
| ordnance pool | `shot_ordnance(view, u, w: Dictionary, ordnance: String) -> String` | `CombatResolution.weapon_can_fire` and `CombatResolution.fire_weapon`. Return `none` for a weapon that consumes nothing. |
| shot kind | `shot_kind(view, attacker, w: Dictionary, target, kind: String) -> String` | `CombatResolution.fire_weapon`, after cooldown and ordnance are spent. Return `cannon`, `missile` or `torpedo` to reroute the shot, or `""` when the faction resolved it itself. |
| engage | `on_engage(view, u, target) -> void` | top of `WingCombat.engage_target`, every tick a wing craft or commander capital engages a target, before the role's own attack behaviour (bombing run, dive strike, passives). Not reached by NPC capitals. |
| engage posture | `engage_profile(view, u, target, profile: Dictionary) -> Dictionary` | `WingCombat.engage_target`, at the `ENGAGE_PROFILE` dispatch. `profile` is the Federation posture of the unit type. Return `{}` for fly-through pursuit or `{"kind": "kite", "kite_range", "break_dist"}` to hold a ring. |
| point-defence intercept | `pd_intercept_chance(view, defender, projectile: Dictionary, chance: float) -> float` | `Projectiles.advance_projectiles`, before the per-tick intercept roll of a PD bubble. `defender` is the unit projecting the bubble. |
| bolt (travelling gun shot) | no hook: call `view._spawn_bolt(attacker, w: Dictionary, target, speed: float) -> Dictionary` (the view's forwarder onto `Projectiles.spawn_bolt`) from `shot_kind` and return `""` | The bolt is projectile kind `bolt`: unguided, aimed at the lead point, hits only its target. Damage and hit chance are computed at the muzzle like a cannon shot; `Projectiles.bolt_step` (in `Projectiles.advance_projectiles`) rolls the hit on arrival and applies it as a `cannon` hit. Point defence, interceptors and the inbound-ordnance scans match only `missile` and `torpedo`, so they never see a bolt. `Projectiles.spawn_projectile` now returns the projectile, so a faction can tag it (a `look` key is read by the projectile draw only). |
| placeholder (render) | `draw_placeholder(canvas, role: String, pos: Vector2, facing: float, col: Color, carrier_class: int) -> bool` | `ShipVisuals.draw_ship` |
| status cues (render) | `draw_status(view, u, screen_pos: Vector2) -> void` | `_draw_unit`, right after the hull bar and under the hull. Shield ring, morale mark. Never writes `fstate`. |
| inspect panel (render) | `inspect_lines(view, u) -> Array` | `_draw_inspect_tooltip`: the returned strings are inserted right under the `HULL` line |
| armory price | no code: `armory_cost_mul` in `defaults()` (faction-wide, not per role) | `FactionHulls.armory_cost(faction, base_cost)`, reached through `CampaignCommands.armory_price(target, base_cost)`: `buy_mod`, `armory_cost` (so `armory_apply`), and the three price labels in `LoadoutScreen.gd` |
| new wing model | no code: `new_wing_model` in `defaults()` (faction-wide; 0 Current, 1 Outdated, 2 Obsolete) | `FactionHulls.new_wing_model(faction, base_model)`, in `CampaignCommands.buy_wing` |

Rules for a trait:

- **Per-unit trait state lives in `u.fstate`** (`String` key → `int`, `float`
  or `bool`). It is folded into `compute_state_hash`. The handler is a shared
  singleton; never keep sim state on it.
- **State hash.** A unit adds `faction` and its `fstate` to the hash only when
  `faction != 0` or `fstate` is not empty, so an all-Federation game hashes
  without any faction fold. Projectiles of every kind are folded after the
  units: `_proj_next_id`, the count, and per projectile in list order its
  `pid`, kind, `target_id` and rounded position.
- **Shot colours are picked at draw time.** A tracer or projectile stores the
  shooter's `team` (a tracer may add `variant_id` and `lighten`); the view
  colours it with `_tracer_color` / `_team_color` against `_local_team`. A
  sim hook never reads a view colour. A fixed-colour cue stores `col` and no
  `team`. A shot also stores the shooter's `faction` as *render data only*, for
  `FxVisuals.projectile_sprite` / `TRACER_TINT` / `MUZZLE`; side still reads as
  side because the side marker is drawn on top.
- **Random numbers** come from `SimRandom` with a key built from the sim tick
  and unit ids.
- **Limits of the hooks today.** A projectile whose shooter died before impact
  is resolved with a stand-in attacker: no `outgoing_damage`, no `on_kill`. For
  a missile or torpedo, `w` in `outgoing_damage` holds only `kind`,
  `damage_mul`, `bias_capital` and `bias_fighter`. Props run no hooks. A
  travelling gun shot has no hook of its own: a faction's `shot_kind` calls
  `view._spawn_bolt(attacker, w, target, speed)` and returns `""`, and
  `Projectiles.advance_projectiles` resolves it in its `bolt` branch (`Projectiles.bolt_step`).
  Point defence reaches a faction only through `pd_intercept_chance`; an own
  screen (Mirror PD) runs from `on_tick`.

#### Draw seam

`ShipVisuals.draw_ship(canvas, faction, unit_type, carrier_class, pos, facing,
col, hull = 1.0, variant = "", size_px = 0.0)` is the only call that draws a
ship. A ship is drawn by the first of these that applies:

1. **Its sprite**, found by `ShipVisuals.sprite_entry()` through `key_chain()`
   and drawn by `_draw_sprite` at its `LENGTH_PX` / `CARRIER_LENGTH_PX` length,
   with a baked side-colour outline (size table and side marker:
   `specs/sprite-assets.md` §2.2 and §3).
2. **Its faction's placeholder**: `draw_placeholder(...)` returning `true`.
3. **The Federation blip**: the canvas' own `_draw_federation_ship(unit_type,
   carrier_class, pos, facing, col, hull, variant)`. `TacticalView` and
   `LoadoutScreen` each have one; it calls the existing `_blip_*` / icon
   functions, which were not moved or changed.

**Status 2026-12-11:** the draw step is wired (`bb0855b`) and all 35 roster keys
have a PNG, so every rostered ship ends at step 1. Steps 2–3 still carry the
hulls with no file: the group-B variants (`carrier_escort`, `carrier_super`,
`support_carrier`, `transport`, `station`, `shuttle`) after their own fallbacks
run out. `variant` is `""`, `stealth` or `decoy` and only means something to the
procedural blip. A sibling entry point, `ShipVisuals.draw_icon(...)`, draws the
simplified list icon from `assets/sprites/icons/<faction>/<role>.png` for the
wing panel / shop / loadout rows, falling back to `draw_ship`.

**Visual key:** `ShipVisuals.visual_key(faction, unit_type, carrier_class)` →
`"<faction>/<role>"`, lower-case. Texture path:
`res://assets/sprites/ships/<faction>/<role>.png`. A commander carrier maps to
`carrier_escort`, `carrier` or `carrier_super` by its class.

Fallback chain (`ShipVisuals.key_chain`): `carrier_escort`, `carrier_super` and
`support_carrier` → that faction's `carrier`; `transport` and `station` → the
Federation's; then the placeholder or blip.

**Asset manifest.** `ShipVisuals.roster_keys()` (35) and
`ShipVisuals.variant_keys()` (21) return exactly this list:

| Faction | Roster keys | Variant keys |
|---|---|---|
| `federation` | `carrier`, `scout`, `fighter`, `heavy_fighter`, `bomber`, `gunship`, `recon`, `frigate`, `destroyer`, `cruiser` | `carrier_escort`, `carrier_super`, `support_carrier`, `transport`, `station`, `shuttle` |
| `cave_cats` | `carrier`, `scout`, `fighter`, `heavy_fighter`, `bomber`, `frigate`, `destroyer`, `cruiser` | `carrier_escort`, `carrier_super`, `support_carrier`, `transport`, `station` |
| `lyceum` | `carrier`, `scout`, `fighter`, `heavy_fighter`, `gunship`, `recon`, `frigate`, `destroyer`, `cruiser` | `carrier_escort`, `carrier_super`, `support_carrier`, `transport`, `station` |
| `litany` | `carrier`, `scout`, `fighter`, `heavy_fighter`, `bomber`, `frigate`, `destroyer`, `cruiser` | `carrier_escort`, `carrier_super`, `support_carrier`, `transport`, `station` |

The sim never reads a texture. Hit radii, hardpoints and ranges come from the
data tables.

#### Names

`Factions.hull_name(faction, role)` is shown in the loadout and shop rows
(`WingData.type_label()`), and in the tactical view through `UnitFactory.hull_label(u)`:
the inspect panel, the wings panel, the primary-target line, and the
WINCHESTER and DAMAGED notifications. A Federation unit keeps the role key it
always showed.

#### Recipe: add to a faction package

- **A hull.** In `scripts/data/factions/<Faction>.gd`, return the role's
  `hull_def` from `hulls()`. Nothing else: every lookup already goes through
  `FactionHulls`. The role must be in the faction's roster in `Factions.gd`.
- **A trait.** Override the hook(s) in the same file. Keep per-unit state in
  `u.fstate`, seeded in `on_spawn`. Put the trait's numbers in `const`s. If no
  hook fits, add the call behind `if u.traits != null:` at the site that owns
  the moment — `TacticalView.gd` or the `scripts/sim/` module the path moved
  to — and the no-op in `FactionBase.gd`. Every hook still receives the view as
  its first argument either way.
- **A placeholder look** (optional, until the sprite exists). Override
  `draw_placeholder`, draw with the canvas' `draw_*` calls and return `true`.
  Keep it to a few lines; sprites replace it.
- **A sprite.** Drop the PNG at the texture path of its visual key. No code.
- **Tests.** `tests/unit/TestFactions.gd` checks every rostered role of every
  faction and shows how to inject a faction double with
  `FactionHulls.register(id, handler)`.

## 5. Work packages

| # | Package | Depends on |
|---|---|---|
| F0a | **Sim foundation:** `faction` on units, wings, battle specs and saves; faction-aware lookups; trait hook points; blip dispatch; faction-aware shop, starting roster, NPC fleets and hangars. Federation only, zero behaviour change. | contract |
| F0b | **Choosing a faction:** new-campaign screen, match setup, lobby picker and roster sync, seats, bot faction, faction tag in the HUD and panels. | contract |
| F1 | **Cave Cats:** data file, traits (claws, pounce, blood scent, dark-sight, weak PD), placeholder silhouettes, tests. | F0a |
| F2 | **Lyceum:** data file, traits (beams, focus, sensors, research, slow turnaround, Mirror point defence), placeholder silhouettes, tests. | F0a |
| F3 | **Litany:** data file, traits (aegis, plasma bolts, zeal, rout), placeholder silhouettes, tests. | F0a |
| F4 | **Balance and integration:** headless faction-duel tool (equal-cost bot fleets, N seeds, win-rate table for all six pairings), `AbstractCombat` weights, bot purchases, docs, `mp_match_test` with mixed factions. | F1–F3 |

**Status:** F0a–F0b `b739984`, F1–F3 `842a7e5` (+ the §7.2 fix pass `9ccfc05`), F4
`4d25974` / `fd157df` / `427b729`. All six packages have landed; the *balance
pass* F4 was meant to enable has not been run — see §7.1 and §7.10.

Tests every faction package must add: registry integrity (every rostered role
resolves stats, weapons and a visual key), each trait in isolation, a determinism
replay with that faction on both sides, and a Federation regression (all
existing suites green).

## 6. Open points

- Carrier classes (Escort / Fleet / Super) keep their meaning for every
  faction. Each faction has one carrier sprite first; the Escort and Super
  variants are group B of `specs/sprite-assets.md`.
  *(State 2026-12-11: still true. Group B is undelivered, so
  `ShipVisuals.key_chain` falls `carrier_escort` / `carrier_super` /
  `support_carrier` back to `<faction>/carrier.png`, drawn at its own length
  from `CARRIER_LENGTH_PX` / `LENGTH_PX`.)*
- Armory: faction weapons reuse the existing slot classes where they fit. A
  slot with no variants shows stock only.
  *(State 2026-12-11: still the rule, and the no-variant case is unexercised —
  every `slot_classes` entry in `CaveCats.gd` / `Lyceum.gd` / `Litany.gd` is one
  of `L_CANNON`, `M_CANNON`, `H_CANNON`, `CAP_CANNON_LIGHT/MEDIUM/HEAVY`,
  `MISSILE`, `TORPEDO`, `CAP_MISSILE`, `CAP_TORPEDO_LR`, and each of those has
  entries in `Weapons.WEAPON_VARIANTS`. If a faction ever did add a class with
  no variants, the armory would render an **empty** variant column rather than a
  synthesized stock row: `LoadoutScreen` iterates `WEAPON_VARIANTS.get(class, [])`
  and `CampaignCommands.stock_variant_id` returns `""`. Decide which of the two
  you meant before adding such a class. Slot *labels* are faction-aware
  (`Weapons.WING_SLOT_LABEL`, keyed on `(faction, role)`); variant *names* are
  not — see §7.5.)
- Pilot names and portraits per faction: not in this pass.
- Faction-specific missions or war-map behaviour: not in this pass.

## 7. Handover: state on 2026-12-07 and next steps

Written mid-flight so a fresh session can pick up. F1–F3 is committed and
pushed as `842a7e5`; the fix pass on top of it (§7.2) was reviewed, verified
and committed on 2026-12-07. **F4 landed on `main` across three commits**
(see §7.2a step 5 and §7.10 for what is in which); results and the open
balance items are in §7.10. Everything below this line that still says
"uncommitted" has been corrected in place.

### 7.1 State

| Step | State | Verified by |
|---|---|---|
| F1–F3 combined tree (`842a7e5`) | Committed, pushed | 2026-12-06: full suite 41 suites / 5103 assertions pass; 12 lockstep matches all LOCKSTEP OK (FED-only `1v1`/`coop`/`campaign` with AI=FED, `1v1` CAT,LYC / LYC,LIT / LIT,CAT, `campaign` CAT,LYC, `coop` with AI = CAT, LYC, LIT). |
| Whole-diff review of `842a7e5` | Done 2026-12-06 | Review agent. No desync bugs. Findings triaged with Milan into Fix / Drop; see §7.3 and §7.8 status blocks. |
| `campaign: sector instances live` harness FAIL | Cause found | 2/5 runs on HEAD and 2/5 on `b739984`, so it predates factions. The harness jumps the host to `adjacent_indices[0]`; when that is the guest's sector the two merge and only one instance is left. Reproducible with match seed 2283737433. |
| Fix pass (§7.2) | Reviewed, committed 2026-12-07 as `9ccfc05` | Diff review: no desync, no loosened assertion; stale hash comment fixed. Full suite 41 suites / 5120 assertions pass. 9 lockstep matches all LOCKSTEP OK with zero `[MPTEST] FAIL`: FED `1v1`, `1v1` LYC,LIT and LIT,CAT, `coop` AI=LIT, and 5× `campaign` AI=FED (the instance check failed 2/5 before H1). |
| F4 (§7.10) | Committed 2026-12-08 as `4d25974` + `fd157df` + `427b729` | Duel tables in §7.10. No stat tuned, every `abstract_mul` still 1.0 — the balance pass itself is **not** done. |
| Phase-1 audit fix pass (`88b4a22`, 2026-12-11) | Committed | 14 defects, several faction-visible: the debrief tagged three of four factions' wings "W" (`WingData.TAG_LETTER` now keyed on the enum); the armory rendered "Slot N" placeholders and mis-aligned short labels (`Weapons.WING_SLOT_LABEL`, keyed on `(faction, role)`); every sector-spawn RNG moved onto `_sector_seed()`. Full suite green, 44 suites. |

### 7.2 Fix pass (2026-12-07)

Seven approved fixes, made by one agent that was stopped before its match runs.
**Since reviewed, verified and committed** — see the §7.1 row; the "working
tree / nobody has reviewed them" framing below is the state at the time of
writing, kept for the record.

1. **Shot colours by side.** Tracers and projectiles store the shooter's
   `team` (plus optional `variant_id` / `lighten`); `TacticalView._team_color`
   and `_tracer_color` pick the colour at draw time against `_local_team`.
   Covers the base cannon tracer, projectile and bolt drawing, and both
   Lyceum beams. A fixed-colour cue keeps `col` and has no `team`.
2. **Shield-absorbed hits count as under fire.** `CombatResolution.apply_damage` sets
   `last_damaged_mission_time` on every hit.
3. **Projectiles in the state hash.** `compute_state_hash` folds
   `_proj_next_id`, the count, and per projectile `pid`, kind hash,
   `target_id`, rounded position. The all-Federation hash changes. A
   comment just above that fold (TacticalView.gd ~:12610, "hashes exactly as
   it did before factions existed") is now stale for the hash as a whole;
   fix its wording.
4. **Stub-equality test restored** in `tests/unit/TestFactions.gd`: registers
   empty packages for `CAT` and `LIT`, runs the brawl, restores the real ones.
5. **H1 harness jump** (`tests/tools/MpMatchTest.gd`): the scripted jump picks
   a neighbour no human holds, or expects one instance when none is free.
6. **H2 script verdict** (`tests/tools/mp_match_test.sh`): any
   `[MPTEST] FAIL` line fails the run; logs are kept on failure.
7. **Docs:** §4.1 (state hash, shot colours, bolt hook) and the status blocks
   in §7.3 and §7.8.

New tests from the pass: `TestMultiplayerSim.gd` (+40 lines),
`TestFactionLitany.gd` (+13), `TestFactionLyceum.gd` (+4). Check them.

### 7.2a Steps left, in order

Steps 1–4 done 2026-12-07.

1. Review the uncommitted diff (`git diff`), hardest at `TacticalView.gd`
   (draw-time colour helpers must stay render-only; the hash fold),
   `TestFactions.gd` (no loosened assertion) and `MpMatchTest.gd` (H1 logic).
   Fix the stale hash comment (item 3).
2. Full suite: `tests/run_tests.sh` (imports assets first — the bare
   `godot --headless --path . res://tests/TestRunner.tscn` goes red on a cold
   `.godot/`).
3. Matches, sequential, with the fixed script: `1v1 2`;
   `MPTEST_AI_FACTION=FED campaign 2`; `MPTEST_FACTIONS=LYC,LIT 1v1 2`;
   `MPTEST_FACTIONS=LIT,CAT 1v1 2`; `MPTEST_AI_FACTION=LIT coop 2`; and
   `campaign 2` on seed 2283737433 (or 5 runs of
   `MPTEST_AI_FACTION=FED campaign 2`). All LOCKSTEP OK, zero `[MPTEST] FAIL`.
4. Commit (one `fix(factions)` commit is fine) and push.
5. **Done and committed (§7.10).** F4 (§5): headless faction-duel tool (equal-cost
   bot fleets, N seeds, win-rate table for all six pairings), `AbstractCombat`
   weights per faction, bot purchases per faction, docs. It landed in three
   commits, not one:
   - `4d25974` *feat(factions): duel tool, off-screen faction weights, bot
     purchases (F4)* — `tests/tools/FactionDuel.gd`, `FactionHulls.abstract_mul`
     + the `AbstractCombat` read, `BotCommander.next_purchase` / `shop` and
     `StrategicConductor._bot_shop`, the `TacticalBotController` `INF`-radius
     fix, `TestAbstractCombat` / `TestBotCommander` /
     `TestTacticalBotController`, `docs/war-simulation.md`, this §7.10.
   - `fd157df` — the hardpoints-on-painted-guns move (`mounts.json`,
     `FactionHulls.hull_length`).
   - `427b729` — the bot carrier standoff + wing targeting rewrite and the
     team-1 fixes in `TacticalView`.

   **Not done in F4:** no stat was tuned, every `abstract_mul` is still 1.0, and
   the balance flags from §7.5, §7.7, §7.8 and §7.9 have not been fed through
   the duel. That is §7.10's "Next, before balance work" item 3, and it is the
   live task.

On the earlier note "only the host printed the FAIL in two `campaign` runs":
the FAIL itself (`campaign: sector instances live`) was caused by the host
jumping into the guest's sector, which H1 fixed — `_plan_travel` now picks a
neighbour no human holds and drops `_expect_instances` to 1 when none is free.
The *asymmetry* is a harness artefact, not a sim one, and it is unrelated to
§11.9 hazard 8 in `specs/multiplayer-plan.md` (that change compares only the
common prefix of the HASH logs; it never touched `[MPTEST] FAIL` lines): every
role runs the same `_report()`, but `_report` fires on wall-clock
`RUN_SECONDS` while the transition it checks fires on `TRAVEL_AT_TICK`, so two
peers at different confirmed ticks can straddle it. `427b729`'s wall-clock
pacing in `LockstepEngine.drive()` narrows that window but does not remove it.
Not reproduced since H1; if it returns, make `_report` fire on a confirmed
tick rather than on elapsed seconds.

### 7.3 Review findings (F2 Lyceum)

Found in a first read of the F2 diff. None is a desync.

**Status (2026-12-07):**

- Fixed: beam colour. Tracers and projectiles store the shooter's team; the
  view picks the colour at draw time (also the base cannon tracer and the
  projectile and bolt draw).
- Fixed: dead guard. The stub-equality block registers empty packages for
  `CAT` and `LIT`, runs the brawl, and restores the real ones.
- Dropped (decided): intercept `remove_at` one-tick bucket lag; the double
  Lyceum beam line (decide on screen); a stealth placeholder for the new
  factions; the circular Lyceum price test; `on_tick` walking every unit
  (revisit in WP5 profiling).

- ~~**Beam colour reads `team == 0`.**~~ **Fixed** — no faction file references
  `C_FRIENDLY` / `C_ENEMY` / `team == 0` any more; the shooter's team travels
  with the tracer and the view resolves the colour at draw time.
- ~~**Dead guard in `tests/unit/TestFactions.gd` `_test_determinism`.**~~
  **Fixed** — `_test_determinism` now registers a bare `FactionBase` for `CAT`
  and `LIT`, runs the brawl twice, and restores the real packages, so the
  stub-equality assertions actually execute.
- **`_test_draw_seam` now skips every faction with a package** (`continue`
  when `traits != null`), so only the Federation is checked there. Fine as
  long as each package suite covers its placeholders; confirm that for all
  three.
- **Intercept removes a projectile with `remove_at` from `on_tick`.** The
  agent notes it can stay one tick in the projectile bucket caches.
  Deterministic, but compare with how the existing point defence removes a
  projectile and use the same path if there is one.
- **`on_tick` walks every unit every tick** to find Mirror and Monitor hulls.
  Cheap today; revisit in WP5 profiling.

### 7.4 Open points reported by the F2 agent (decisions, not bugs)

- Focus "held" means continuous firing per hardpoint; the ramp survives a
  pause of the beam's cooldown plus 1.0 s (`FOCUS_HOLD_GRACE`).
- Intercept numbers are the agent's picks: Mirror 320 px / 0.8 s / 55 %,
  Monitor 520 px / 0.5 s / 65 %. It runs on its own cooldown and costs no gun
  damage.
- All per-hull weapon numbers are first-pass picks (the spec gives none).
- Archive sensors: 1610 px, commander carrier only; NPC carriers keep detect 0.
- The armory discount follows the commander's faction, not the wing's.
  *(Confirmed in code: `CampaignCommands.armory_price(target, base)` →
  `FactionHulls.armory_cost(target.faction, base)` — `target` is the commander's
  `PlayerState` / `GameManager`, never the `WingData`.)*
- `hull_mul` and `cost_mul` also apply to the CARRIER role.
  *(Half of this has drifted. `hull_mul` does: `_faction_spawned` reads
  `FactionHulls.hull_mul(u.faction, role_of(u.unit_type))`, and `role_of` gives
  `"CARRIER"` for a commander carrier. `cost_mul` does **not** reach any carrier
  price: the only two `FactionHulls.cost` call sites are `CampaignCommands`
  `wing_cost` and the per-craft refill, both wing-only, and
  `GameManager.upgrade_carrier` charges no score at all. A `cost_mul` on a
  `"CARRIER"` hull row is inert today — either wire the upgrade through it or
  drop the claim.)*
- New hull-def keys, both in `defaults()`: `armory_cost_mul`
  (`FactionHulls.armory_cost`, via `CampaignCommands.armory_price`) and
  `new_wing_model` (`FactionHulls.new_wing_model`, in `buy_wing`).
  *(Both confirmed. Note `armory_cost_mul` is read **faction-wide** off
  `handler(faction).defaults()`, not through the per-role merge, so putting it
  on a hull row does nothing. Only the Lyceum sets either key.)*

### 7.5 Seen by the F2 agent, outside its package

All six still hold as of 2026-12-11 unless marked.

- A cannon hit under 0.001 hull is dropped (`if dmg > 0.001`). About 18 % of
  a Prism's hits on a cruiser vanish. Existing behaviour for every faction,
  but it bites low-damage beams most. ~~Decide in F4.~~ **F4 decided nothing
  here** — the guard is unchanged and the tracer is still spawned before it, so
  the shot is drawn and does nothing. Still open.
- Armory variant *names* (Railgun, Plasma Lance) are Federation cannon names
  shown on Lyceum beams. Still true: `Weapons.WEAPON_VARIANTS` has one global
  name per variant and nothing consults the faction. (Slot *labels* were a
  separate bug and are fixed — `Weapons.WING_SLOT_LABEL`, keyed on
  `(faction, role)`, `88b4a22`.)
- A Lyceum station prop keeps Federation cannons (props have no hull def).
  Still true: `_faction_spawned` is not called for props.
- Long Lance Salvo never triggers on the Theorem (no torpedo hardpoints) and
  PD Surge's missile force-fire does nothing on the Monitor. Ability
  availability per faction is F1's area; check what F1 built. Still true —
  the Theorem's `slot_classes` are three cannons, and the HUD readout keys on
  the role (`_ability_readout`), not the hull.
- Lyceum wings skip the carrier-stores and RTB fuel charge on docking, because
  their max ordnance is 0. Probably wants a flat charge. Still true:
  `_consume_carrier_ammo_on_dock` returns early when
  `max_missiles == max_ammo == max_torpedoes == 0`, which also skips
  `Weapons.FUEL_COST_RTB`.
- Agents share the session scratchpad; one overwrote another's file. Give each
  agent its own subfolder next time.

### 7.6 Never seen on screen

Everything in F1–F3 was built headless. To look at in the running game:
placeholder silhouettes per faction and role (size, readability against
Federation blips), the Lyceum beam line and focus cue, the intercept flash, no
ammo bars on Lyceum wings, loadout and shop prices (×0.6 armory, ×1.4 wings),
dock time ×1.5, and the Archive's 1610 px vision. Add the Cave Cats and Litany
items from their agents' reports.

**Covered headlessly since (still worth a look, but no longer unverified):**

- *Placeholder silhouettes* — largely moot: all 35 roster ships now draw from
  painted sprites (`specs/sprite-assets.md` groups A and C are delivered), so a
  placeholder only appears for a hull with no PNG. `TestShipSprites.gd` asserts
  every delivered roster key loads, resolves through `sprite_entry`, has a
  `mounts.json` entry, keeps its data-table length, falls back correctly, scales
  with zoom and maps hardpoints; `_test_placeholders` in each faction suite
  still exercises the placeholder geometry.
- *Loadout and shop prices* — `TestFactionLyceum._test_prices`.
- *Dock time ×1.5 and the Archive's 1610 px* — `TestFactionLyceum._test_numbers`.
- *Litany cue data* (shield ring, rout chevron, inspect lines) —
  `TestFactionLitany._test_cues`.
- *HUD glyph coverage* — `TestHudGlyphs.gd` (added in `427b729`).

Still genuinely eyes-only: the Lyceum beam line and focus cue, the intercept
flash, the absent ammo bars, the pounce cue, the bolt streaks, and whether the
shield ring clutters a fighter swarm.

### 7.7 F1 Cave Cats: report summary (added after hand-back)

**Hooks added** (generic, guarded, rows in the §4.1 table):
`on_engage(view, u, target)` at the top of `WingCombat.engage_target`;
`engage_profile(view, u, target, profile) -> Dictionary` at the
`ENGAGE_PROFILE` dispatch; `pd_intercept_chance(view, defender, projectile, chance) -> float`
in `Projectiles.advance_projectiles` before the PD-curtain roll.

**Decisions and deviations from §1.2 (confirm or change):**

- Unguided rockets reuse the `"torpedo"` projectile kind with turning 0
  (range 320 px, 420 px/s, 1.4 s life, 3.0 s cooldown). So: capital targets
  only, they drain the torpedo pool (Maul 12 per craft, Fang 2), PD curtains
  and the Lyceum intercept treat them as torpedoes.
- Pounce: small craft only; triggers between 600 and 750 px (the 750 px upper
  bound is the agent's addition); a leader's pounce pulls in ready wingmen;
  cooldown counts from the start; rockets launched mid-pounce get ×1.5; NPC
  flights pounce too.
- Blood scent is stored per craft. Escort capitals in a wing also gain it and
  never dock, so theirs lasts the battle. Probably wants a cap by time or
  small craft only.
- Weak PD: anti-fighter is data (`bias_fighter` ×0.6 on capital rows);
  anti-missile is the `pd_intercept_chance` hook ×0.6, which has no live Cave
  Cats user because the Den Ship has no curtain.
- Ravager: `salvo_charges = 0` at spawn, no ability hook.
- Claws and dark-sight apply to every hull, capitals included.
- Stat multipliers the spec does not give: Den Ship speed ×1.30, accel ×1.20,
  turn ×1.10; Prowler speed ×1.20, accel ×1.20, turn ×1.10; Ravager and Pride
  Ship speed ×1.10.
- The Prowler keeps one short (460 px) anti-fighter missile rack.
- Postures: Whisker and Ravager pursue instead of kiting; the Pride Ship
  circles at 0.90 × its longest beam-gun range and breaks away at 0.40 ×.

**To check before commit:**

- ~~**Intermittent harness FAIL in `campaign 2`**~~ **Closed by the §7.2 fix pass
  (committed 2026-12-07).** Both halves landed: `MpMatchTest._plan_travel` picks
  the first neighbour no human commander holds, and sets `_expect_instances = 1`
  when none is free (H1); `mp_match_test.sh` now fails the run on any
  `[MPTEST] FAIL` line and keeps the logs (H2). The §7.2a note on *who* printed
  the FAIL is answered there.
- `MPTEST_FACTIONS=CAT,CAT campaign 2` does not put Cave Cats on both sides:
  the campaign AI side is RANDOM. Set `MPTEST_AI_FACTION` for a real mirror run.
  *(Still true — `MpMatchTest` only asserts the AI side faction when
  `MPTEST_AI_FACTION` is set.)*

**Seen outside the package:**

All four still hold as of 2026-12-11.

- The Ravager's HUD still shows "SALVO 0 [L]"; Crash Reload does nothing for it.
  (`_ability_readout` matches on `unit.unit_type`, and the Ravager's is
  `"DESTROYER"`.)
- TORPEDO armory variants rename and scale the rockets but cannot guide them.
  (A variant's `torpedo_turn_mul` scales `TORPEDO_TURN` at spawn; a Cave Cats
  rocket's turning is 0, so every multiplier is still 0.)
- NPC Cave Cats capitals never reach `on_engage` / `engage_profile` (NPC
  pursue machine); only commander escorts get the Pride Ship ring. (Both hooks
  fire only from `WingCombat.engage_target`, which is on the commander-wing path.)
- `GameManager.new_campaign` does not reset `deployed_wing_indices` /
  `reserve_wing_indices` (the test works around it with `set_default_loadout()`).
  (`_reset_local_to_fresh_campaign` clears the stores, mods, variants and
  designation but not the two loadout index arrays; only `set_default_loadout`
  does.)
- Balance flags for F4 (single scratch duels, indicative only): cannons do
  almost no damage to fighter flights for any faction, so missile-less Cave
  Cats may dogfight poorly; the Whisker does about 0 to a frigate; a Claw wing
  deals more to a frigate than Federation fighters (0.45 vs 0.32 hull) but
  takes far more (0.97 vs 0.18).

**On screen (never seen):** crescent / prong placeholders per role; the pounce
cue (two amber tracers) and the speed burst from about 700 px; Maul rocket runs
closing to about 270 px and missing a turning capital; the Pride Ship circling
beam-on at about 600 px; the Den Ship without a PD curtain button; "SALVO 0"
on the Ravager; armory hardpoint labels.

### 7.8 F3 Litany: report summary (added after hand-back)

**Hooks added** (rows in the §4.1 table): render-only
`draw_status(view, u, screen_pos)` in `_draw_unit` after `_draw_hull_bar`, and
`inspect_lines(view, u) -> Array` in `_draw_inspect_tooltip`. No hook for the
bolt: a faction's `shot_kind` calls `view._spawn_bolt(attacker, w, target, speed)`
and returns `""`. `Projectiles.spawn_projectile` now returns the projectile dictionary.
`Projectiles.advance_projectiles` has one unguarded `if p_kind == "bolt":` branch
(`Projectiles.bolt_step`).

**Status (2026-12-07):**

- Fixed: shielded carrier jump. `CombatResolution.apply_damage` sets
  `last_damaged_mission_time` on every hit, absorbed or not.
- Fixed: projectiles (all kinds) are folded into `compute_state_hash`.
- Fixed: §4.1 "Limits of the hooks today" describes the bolt.
- Fixed: harness. The scripted jump picks a neighbour no human holds (or
  expects one instance when none is free), and `mp_match_test.sh` fails a run
  on any `[MPTEST] FAIL` line and keeps its logs on failure.

**To check in review (my flags, not the agent's) — all four closed; kept as the
record of what was changed and where:**

- ~~**Bolts are not in the state hash.**~~ Fixed: `compute_state_hash` folds
  `_proj_next_id`, the projectile count, and per projectile its `pid`, kind
  hash, `target_id` and rounded position — all kinds, bolts included.
- ~~**Shielded carrier can jump out under fire.**~~ Fixed: `CombatResolution.apply_damage` sets
  `defender.last_damaged_mission_time = _mission_time` unconditionally, after
  the `incoming_damage` hook, so a fully absorbed hit still starts
  `CARRIER_JUMP_FIRE_GRACE`.
- ~~**§4.1 "Limits of the hooks today" says a plasma bolt has no hook.**~~
  Fixed: §4.1 now describes `shot_kind` → `view._spawn_bolt(...)` → the `bolt`
  branch of `Projectiles.advance_projectiles`.
- ~~**Same campaign harness FAIL as in §7.7.**~~ Fixed by H1 + H2 — see §7.7.

**Decisions and deviations from §1.4 (confirm or change):**

- Bolt: new projectile kind `"bolt"`; weapon rows stay `kind: "cannon"`.
  Damage and hit chance are computed at the muzzle like a cannon shot;
  unguided, aimed at the lead point; on arrival it still rolls the cannon hit
  gate; hits only its own target; lands through `CombatResolution.apply_damage(..., "cannon")`.
  Point defence, the PD bubble and the Lyceum intercept never see it.
- `BOLT_SPEED = 420` px/s is the agent's number (a missile is 380). Share of
  bolts reaching the target in the test brawls: about 61–73 % against small
  craft, 91–95 % against capitals. Net: about 0.9× a Federation gun against
  agile craft, 1.6× against capitals.
- Plasma torpedo stays kind `"torpedo"` (tag `look = "plasma"`, draw only): it
  homes and can be intercepted. It also gets the plasma damage rule (×1.4,
  ×1.75 against capitals) through `outgoing_damage`; tuning candidate. A
  plasma torpedo whose shooter died loses that multiplier (existing hook limit).
- Shield: points are in normalized hull units, so 35 % / 50 % is of the hull
  including the ×1.25; any damage restarts the 4 s delay; a break sets 10 s
  and later hits do not shorten it; docking refills it; overflow from a
  missile or torpedo that breaks the shield reaches the hull unscaled.
- Zeal and rout: docked craft get neither; a second death restarts the rout
  clock without stacking; zeal and rout multiply (×1.15 × 0.75); a bolt uses
  the values from when it was fired.
- Numbers beyond the spec: Reliquary and Basilica speed ×0.90, Votary detect
  ×1.10, hull-specific weapon and ordnance loadouts.
- Balance flag for F4: the LIT/LIT brawl dealt about a quarter of the hull
  damage of LIT/FED over the same 240 ticks; mirror fights may drag.

**On screen (never seen):** bolt streaks that visibly fly and miss a turning
fighter; the glowing head on Censer and Deacon torpedoes; the shield ring
(full circle, shrinking arc, pulse while recharging, four ticks when down) and
whether it clutters a fighter swarm; the red rout chevron; `SHIELD`, `ZEAL`,
`ROUT` lines in the inspect panel; arch / spire / fork placeholders.

### 7.9 Smaller items from the reports

- Cave Cats weapon layouts (agent's picks): Den Ship has bow and beam guns and
  nothing aft; Ravager has 2 fixed bow guns and 3 all-round turrets (fixed
  arcs rarely bear in a fly-through brawl); Pride Ship has 3 heavy guns per
  beam plus fore and aft mediums.
- ~~Tracer colours are team-based everywhere, so the pounce cue is the only
  faction-specific weapon effect for Cave Cats.~~ **Superseded by `bb0855b`**
  (*feat(sprites): draw ships from sprites, faction engine and weapon fx*).
  `scripts/render/FxVisuals.gd` now carries per-faction `ENGINE` (core / glow /
  plume / flicker, plus `ragged` for the Cave Cats and `ring` for the Lyceum),
  `MUZZLE` flash colour for all four factions, `TRACER_TINT` (Federation white,
  Cave Cats amber), and `projectile_sprite()` picks the `rocket` sprite for a
  Cave Cats shot. The side marker is still drawn on top, so side still reads as
  side — see `CLAUDE.md` § Visual Style.
- Balance flag for F4: Federation escort cruiser and destroyer kite rings
  (836 / 1100 px) leave few guns bearing in an isolated duel.
- "New wings arrive on the Current model" was already true for every faction;
  the `new_wing_model` key only pins it for the Lyceum.
- `tests/unit/TestFactions.gd` was edited by two agents (F2 and F3) although
  it was on neither brief: the draw-seam loop skips factions with a package,
  the variant check draws a `FED` frigate, the Lyceum fighter price compares to
  `wing_cost(LYC, FIGHTER)`, and the stub-equality block is guarded (dead, §7.3).
- Older open items that are not faction work stay in `TODO.md`: faction
  pickers never seen on screen, lobby row overflow, other commanders' carrier
  class drawn as the local one, campaign MP WP4b / WP5.
  - *The sprite draw step is done* (`bb0855b`, `2ebed74`, `fd157df`): groups A
    and C of `specs/sprite-assets.md` are delivered and `ShipVisuals` /
    `FxVisuals` draw them.
  - *Other commanders' carrier class* is still wrong:
    `TacticalView._draw_unit` passes `GameManager.carrier_class` (the **local**
    commander's) for every carrier it draws. Render-only, so not a desync, but
    in a match every carrier shows the local player's class silhouette.
- Defaults in `specs/sprite-assets.md` §3 (side colour as a game-drawn marker,
  faction palettes, one carrier image per faction first, the art style) were
  never explicitly confirmed, but the delivered set follows all four, so they
  are settled in practice.

### 7.10 F4 balance and integration (2026-12-08; committed as `4d25974`, `fd157df`, `427b729`)

> **The balance pass ran on 2026-12-12 and its verdict is that the duel tool
> cannot answer the balance question as configured.** 540 battles, both
> argument orders, 48 per pairing. Per faction: **LYC 96.5 / LIT 70.1 /
> FED 27.1 / CAT 6.2** — strictly transitive, no rock-paper-scissors, and a
> reproduction of the `427b729` baseline (the `88b4a22` RNG-key changes moved
> balance not at all).
>
> **But the table measures `BUY_WEIGHTS`, not the factions.**
> `BotCommander.next_purchase` is a deterministic greedy pick over a
> hand-authored constant (`want / (1 + owned)`, ties resolved by `WING_COSTS`
> order, no RNG anywhere in the choice), so for a given `--budget` every
> faction buys the *identical* fleet in every battle on every seed; across
> seeds only the map and a start offset vary. A two-way control separates the
> variables: changing every map (seed 1 → 501) shifts the result by **≤ 4
> points** with the ranking unchanged, while changing the budget
> (3000 / 5000 / 9000) takes Lyceum from **50 % → 100 % → 96 %** and flips the
> LYC-LIT pairing from **0 % to 100 %**. At 3000 the shopper denies Lyceum its
> Mirror gunship and second Lancet and Lyceum collapses. The strongest faction
> changes with the shopping list.
>
> **So: do not tune a per-hull number from this table.** That would be tuning
> to a purchase-AI artefact — the same mistake this section correctly refused
> to make one layer down when it declined to set `abstract_mul` from an
> untrusted table. Before the numbers in §7.4 can be judged, the fleet has to
> become an explicit variable (`--fleet`, or sweep budgets and report the
> matrix of matrices), then role-matched mirrors to isolate single hulls.
>
> Three concrete results that do stand on their own:
> - **"Equal cost" inverts at high budgets.** At `--budget 9000` the Super
>   carrier's 12 bays / 6 escorts bind before the budget does, so FED/CAT/LIT
>   stop at ~6400 points while LYC spends 8820 — the ×1.4 `cost_mul` faction
>   fields ~35 % *more* value on a nominally equal budget. Compounded by
>   `WING_COSTS` having no CARRIER entry (§7.4's claim that `cost_mul` applies
>   to the CARRIER role is wrong): both carriers are issued free, so Lyceum
>   pays its surcharge on wings and nothing on the strongest unit on the field.
> - **Monitor's 520 px / 0.5 s / 65 % intercept has never executed.** Zero
>   times in 540 battles — the bot never buys a Monitor at the default budget.
>   Mirror's 320 / 0.8 / 55 % is suspect #1 for the Lyceum result, by its
>   correlation with the budget-3000 collapse. Archive's 1610 px sensors are
>   exonerated.
> - **Side bias is not ruled out.** The tool's internal side-swap forces the
>   side-0 rate to a mechanical 50 % whenever a faction wins 100 %, so it is
>   not evidence of fairness. The real control is the mirror duels: pooled
>   **53/95 = 55.8 %, CI [45.8, 65.4]** — not significant, far too small to
>   explain a 48-0, but up to ~15 points of side advantage remains possible.
>
> Two §7.7/§7.8 flags are **confirmed**: missile-less Cave Cats dogfight poorly
> (CAT retains 2 % of fleet value against LYC), and Litany mirrors drag (15 of
> 24 hit the time cap, 384 s mean, one draw). The "bot carriers dive into the
> enemy carrier" flag is **stale and closed** — the standoff rewrite is live
> and losers now retain 2–15 % of fleet value over 88–247 s, where before it
> was ~86 % over 50–90 s (carrier-only deaths).
>
> Full report: session scratchpad `balance_duels.md`.

**What was built**

- **Duel tool** `tests/tools/FactionDuel.gd`. Two bot commanders, each with an
  equal points budget, buy their own faction's wings through
  `BotCommander.shop`. They then fight one co-located battle on a contested
  sector, and the tool prints a win-rate table for every pairing. Sides swap
  on odd seeds. Every random draw goes through `SimRandom`, so a run is
  reproducible. The tool writes its saves to `user://faction_duel_save.json`
  and deletes the file afterwards.
  - Run: `godot --headless --path . --script res://tests/tools/FactionDuel.gd -- --seeds 8 --verbose`
  - Other flags: `--budget P` (default 5000), `--class 0|1|2` (default 2),
    `--minutes M` (default 8), `--pairs FED-CAT,LYC-LIT`, `--seed S`.
  - All six pairings with 8 seeds take about 14 minutes.
- **Off-screen weights.** A hull's `abstract_mul` key (see the hull table in
  §4.1) scales its class weight in `AbstractCombat`. It applies to garrison
  classes through the side's faction (`WarStateManager.side_faction`), and to
  a commander's carrier and wings through their own faction. The read is
  `FactionHulls.abstract_mul`. No faction sets the key yet, so every weight is
  1.0 and the Federation result is unchanged.
- **Bot purchases.** `BotCommander.next_purchase` / `shop` spend score on the
  bot's own faction through `CampaignCommands.buy_wing`. The pick is greedy:
  value = `BUY_WEIGHTS[faction][type] / (1 + owned)`, and the wing must be
  affordable and fit in a bay or escort slot.
  `StrategicConductor._bot_shop` calls it when a bot sits in a sector held by
  its own side.
- **Bug fix found by the tool.** `TacticalBotController` searched for enemies
  with radius `INF`. That makes `TacticalView._bucket_nearest` walk no rings
  and find nothing, so bots never ordered their wings to ATTACK, in live play
  as well. The search now uses `ENEMY_SEARCH_RANGE` (25000 px, more than the
  world diagonal). A test in `TestTacticalBotController` guards it.

**Duel result** (8 seeds, 5000 points, Super carrier, 8 min cap). The win % is
the first faction's.

| Pairing | Win % | Mean time to kill (s) | Surviving A % | Surviving B % |
|---|---|---|---|---|
| FED-CAT | 100 | 71 | 98 | 86 |
| FED-LYC | 0 | 61 | 86 | 100 |
| FED-LIT | 0 | 84 | 86 | 98 |
| CAT-LYC | 0 | 54 | 86 | 100 |
| CAT-LIT | 0 | 72 | 86 | 100 |
| LYC-LIT | 87.5 | 74 | 92 | 86 |

Per faction: LYC 96 %, LIT 71 %, FED 33 %, CAT 0 %.

Fleets bought for 5000 points:
- FED: Fighter, Bomber, Cruiser, Heavy Fighter, Destroyer, Frigate
- CAT: Claw, Fang, Ravager, Maul, Prowler, Pride Ship
- LYC: Lancet ×2, Proof, Prism, Mirror
- LIT: Acolyte, Basilica, Censer, Deacon, Penitent, Verger

**No stat was tuned, and every `abstract_mul` stays at 1.0.** Every battle
ends with one carrier killed in 50–90 s, and the loser's fleet is otherwise
intact (about 86 % survives). The bot drives its carrier at the enemy, which
also includes the advancing enemy carrier, so both carriers close to gun range
and the stronger carrier wins every time. The table ranks carriers
(LYC > LIT > FED > CAT; the Cave Cats Den Ship has no aft guns and weak point
defence). It says nothing about the hull mix. Tuning hulls from it would be
tuning to a bot AI artefact.

A mode that parked both carriers so the wings would fight was tried and
dropped. Wings on ATTACK engage only enemies they can see, so they hovered
near their carriers and nothing fought, even with the carriers 1000 px apart.

**Hardpoints moved onto the painted guns (2026-12-08, `fd157df`).** Every
hull's `hp_x` / `hp_y` now sits on a gun painted on its sprite
(`assets/sprites/ships/<faction>/mounts.json`, copied by hand: the sim never
reads it). Scale: `Weapons.HULL_LENGTH` per role, read through
`FactionHulls.hull_length(unit_type)`; `hp = n / 0.88 * HULL_LENGTH`, so
`hp / HULL_LENGTH` × the drawn sprite length places a muzzle flash. Capital
muzzles moved far forward (the carrier bow guns are ~47 px ahead of the
centre). The all-Federation state hash changes with it (projectile positions).

Duel after the move, before any tuning (8 seeds, same options):

| Pairing | Before move | After move | Kill (s) after |
|---|---|---|---|
| FED-CAT | 100 | 100 | 71 |
| FED-LYC | 0 | 0 | 61 |
| FED-LIT | 0 | 12.5 | 84 |
| CAT-LYC | 0 | 0 | 54 |
| CAT-LIT | 0 | 0 | 72 |
| LYC-LIT | 87.5 | 100 | 74 |

Per faction after: LYC 100 %, LIT 62.5 %, FED 37.5 %, CAT 0 %.

**Carrier-only tuning cannot reach 35–65 % (tried 2026-12-08, all reverted).**
A per-tick probe of single battles shows why:

- Both bot carriers drive head-on and pass within 20–50 px of each other.
  Wings sit airborne by their carrier until their side sees an enemy, then
  every wing dives the enemy carrier. The wings never fight each other.
- The loser's carrier goes from ~95 % to 0 in 2–4 s of wing alpha strike;
  the winner's often takes under 10 %. That is why the loser always keeps
  exactly 86 % (everything but its carrier).
- Against the Lyceum, the Federation's damage is mostly torpedoes and the
  Lyceum escorts screen them, so the Archive is barely touched whatever its
  hull.

Measured (FED-LYC unless noted, 8 seeds, FED win %):

| Change | Result |
|---|---|
| Den Ship hull ×1.35 + bow guns 0.65 → 0.80 | CAT still 0 % in all three pairings; dies 0–5 s later |
| Reliquary hull 1.25 → 1.05 | FED-LIT 12.5 %, LYC-LIT 100 %: no change |
| Archive hull ×0.75 | 0 % |
| Archive sensor 5.75 → 3.5 / 2.0 / 1.0 | 0 / 0 / 12.5 % |
| Archive sensor 1.5, hull ×0.7 / 0.55 / 0.4 / 0.25 | 0 / 0 / 0 / 0 % |
| Archive sensor 1.5, hull ×0.15 | 25 % |

So the Archive's hull would have to drop to about a seventh of the
Federation's, and its sensors to the Federation's, before FED-LYC even
reaches 25 %; Cave Cats need several times the hull. Both erase the stated
identity. What decides the duel is the wing mix and how the bot flies it
(who sees first, torpedo vs beam alpha, escort point defence), not the
carrier. No carrier value was changed, and every carrier `abstract_mul`
stays at 1.0: the duel gives no carrier signal to set it from.

**Bot carrier standoff and wing targeting (2026-12-08, `427b729`).**
`TacticalBotController` was rewritten so the duel measures fleets rather
than carriers. Bots still act only through `CommandData`, and every decision
reads only synchronized state.

- **Carrier standoff.** The bot measures the front from the nearest enemy
  *combat* unit (wing or escort), not from a centroid that includes the enemy
  carrier. The front falls back to the enemy carrier only when nothing else
  is left. The carrier holds `CARRIER_STANDOFF` (1500 px) short of the front
  and does nothing inside a 350 px band. When an enemy capital comes within
  1100 px it retreats directly away from it (clamped to the world edge).
  Enemy wings alone never make it flee: its own guns and point defence
  handle those.
- **Wing targets.** Each airborne leader gets a `SET_STRIKE_TARGET`, chosen
  from what its side can see (`_vis_units_for(team)`) within 2500 px. The
  score is `EnemyAI.target_score` (the same per-airframe rules player
  wings use) plus two role factors:
  - Screen types (fighter, gunship, frigate, scout) weight enemies within
    1000 px of their own carrier ×0.2.
  - Strike types (heavy fighter / torpedo craft, destroyer, cruiser) weight
    capitals ×0.15.

  A wing keeps its current target until something scores better by 2×, so
  targets don't flip every pass. A target that slips into fog is kept within
  1500 px.
- **When nothing is visible**, the wing does not idle on ATTACK. It
  waypoints to a rally point 1200 px ahead of its carrier toward the front
  (700 px while far away), so the wings lead and the carrier follows.
- **Team-0 assumptions fixed in TacticalView**, so team-1 commanders (bot or
  human) behave like team 0:
  - `_nearest_enemy_to_carrier`: a team-1 carrier's escorts used to "engage"
    their own side.
  - `CarrierAuto.carrier_broadside_threat`.
  - `EnemyAI.follower_pick_target`: the STRIKE preference.
  - `EnemyAI.move_follower`: promotion.

  Team 0 behaves exactly as before. The all-Federation state hash is
  unchanged (TestDeterminism green).

A per-tick probe (FED-CAT, 2 seeds):
- **Contact.** It comes at about 20 s.
- **Wing targets.** From then on almost every leader targets enemy craft or
  escorts. The enemy carrier is a target only in single passes, late.
- **Carrier distance.** The closest the carriers came was 1826 / 2215 px,
  where before they passed within 20–50 px.
- **Losses and the decision.** The first wing died at about 25 s, the battle
  was decided at 220–480 s, and the carrier that died had lost its screen
  first: in seed 2 it had 2–4 airborne wings against 17 with 15 enemies
  within 900 px.

Duel after the change. Same options (8 seeds, 5000 points, Super carrier,
8 min cap), with the hp_index fix for content-equal hardpoints in the tree:

| Pairing | Win % before | Win % after | kill / cap | Decision (s) after | Surv A % | Surv B % |
|---|---|---|---|---|---|---|
| FED-CAT | 100 | 100 | 7 / 1 | 239 | 45 | 8 |
| FED-LYC | 0 | 0 | 8 / 0 | 105 | 12 | 64 |
| FED-LIT | 12.5 | 0 | 6 / 2 | 247 | 20 | 62 |
| CAT-LYC | 0 | 0 | 8 / 0 | 80 | 0.5 | 87 |
| CAT-LIT | 0 | 0 | 8 / 0 | 224 | 7 | 79 |
| LYC-LIT | 100 | 100 | 8 / 0 | 132 | 44 | 36 |

Per faction after: LYC 100 %, LIT 67 %, FED 33 %, CAT 0 %.

**What the new table shows:**
- **The winners are the same, but battles are now fleet fights.** A battle
  takes 80–250 s instead of 50–90 s. The loser's fleet is mostly gone
  (0–20 % survives, where 86 % used to), and the winner pays for it
  (45–87 % survives instead of 86–100 %).
- **The outcome now reflects the wing mix.** Cave Cats lose every pairing
  with almost nothing left. Lyceum beat the Federation and Cave Cats
  outright.
- **LYC-LIT is the exception.** The Litany often keeps 40–60 % and still
  loses its carrier, so the Lyceum strike craft still reach the Reliquary
  through an intact screen. It is the first place to look when tuning.

**Next, before balance work:**

1. Done (2026-12-08): carrier standoff and wing targeting, above.
2. Done (2026-12-08): wings with nothing in sight advance to a rally point
   ahead of their carrier instead of idling on ATTACK.
3. **Then** feed the balance flags from §7.5, §7.7, §7.8 and §7.9 through the
   duel, and set `abstract_mul` from the table.
4. **Bot score.** Confirmed in code, still open. *No* battle credits score to a
   commander today: `TacticalView._build_commander_outcome` sets
   `co.score_delta = 0` unconditionally, and `AbstractCombat.resolve` returns an
   outcome-tier dictionary with no per-commander block at all, so
   `GameManager.apply_battle_result`'s `ps.score += co.score_delta` is always
   `+= 0` and `add_score_for` has no caller on the battle path. `_bot_shop`
   therefore spends whatever score a bot was seeded with and nothing more.
   Decide where a bot's income comes from (a tier-scaled `score_delta`, or a
   per-tick strategic stipend) before reading anything into the duel tables.

