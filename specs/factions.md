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
    speed ×1.5 and damage ×1.5 for 2.5 s. 12 s cooldown per craft.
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
| `scripts/data/factions/Federation.gd`, `CaveCats.gd`, `Lyceum.gd`, `Litany.gd` | One package per faction. The three non-Federation files are stubs. |
| `scripts/data/FactionHulls.gd` | The one resolver: stats, weapons, ordnance, slots, cost, hull points by `(faction, role)`; role substitution; the handler registry. |
| `scripts/render/ShipVisuals.gd` | The one draw entry point and the visual-key resolver. |

Reference all of them with `const X = preload(...)`, never by bare class name.

#### Faction on the data

| Where | Field | Filled from |
|---|---|---|
| `TUnit` | `faction`, `traits`, `fstate`, `cloak_reveal_range` | `_stamp_faction(u, faction)` at every spawn |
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
| Purchase (`CampaignCommands.buy_wing`) | refused; `wing_cost` returns -1. Bots have no purchase code yet; they will go through the same command. |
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

| Hook | Signature | Called from (`TacticalView.gd`) |
|---|---|---|
| spawn | `on_spawn(view, u) -> void` | `_faction_spawned(u)`, the last step of `_spawn_carrier`, `_spawn_match_carrier`, `_spawn_player_craft`, `_new_enemy`, `_new_enemy_wing`, `_new_npc_friendly`. Stats, hull multiplier, weapons and perks are set. |
| weapons built | `on_weapons(view, u) -> void` | end of `_populate_weapons`, on spawn and on every rebuild |
| per tick | `on_tick(view, dt: float) -> void` | `_sim_step`, before the in-system jump block. Once per faction that has spawned a unit in the view (`_active_factions`), not once per unit. |
| outgoing damage | `outgoing_damage(view, attacker, w: Dictionary, defender, dmg: float) -> float` | return of `_roll_damage`: after attack power, pilot skill, weapon multipliers and target bias, before ace-crit and HUNTER |
| incoming damage | `incoming_damage(view, attacker, defender, dmg: float, kind: String) -> float` | `_apply_damage`, after the hull multiplier, just before `hull -= dmg`. `kind` is `cannon`, `missile` or `torpedo`. |
| hit chance | `target_evasion(view, attacker, w: Dictionary, defender, evasion: float) -> float` | `_apply_cannon_damage`, before the hitscan miss roll |
| detection | `on_visibility(view) -> void` | `_update_visibility`, after both sides' sets are rebuilt. Edit them through `view._vis_set_for(team)`. |
| cloak reveal | no code: `cloak_reveal_range` on the hull | `_reveal_cloaked`, at the top of `_update_visibility`. A cloaked opponent in range is held decloaked through `cloak_decloak_until`, so every cloak check agrees. |
| kill | `on_kill(view, attacker, victim) -> void` | `_apply_damage`, kill branch, for the killer's faction |
| death | `on_death(view, victim, attacker) -> void` | `_apply_damage`, kill branch, for the victim's faction; also for each wing that burns in a destroyed carrier's hangar |
| dock | `dock_time(view, u, seconds: float) -> float` | `_dock_time(u, damage)`, used by all four docking sites |
| ordnance pool | `shot_ordnance(view, u, w: Dictionary, ordnance: String) -> String` | `_weapon_can_fire` and `_fire_weapon`. Return `none` for a weapon that consumes nothing. |
| shot kind | `shot_kind(view, attacker, w: Dictionary, target, kind: String) -> String` | `_fire_weapon`, after cooldown and ordnance are spent. Return `cannon`, `missile` or `torpedo` to reroute the shot, or `""` when the faction resolved it itself. |
| placeholder (render) | `draw_placeholder(canvas, role: String, pos: Vector2, facing: float, col: Color, carrier_class: int) -> bool` | `ShipVisuals.draw_ship` |

Rules for a trait:

- **Per-unit trait state lives in `u.fstate`** (`String` key → `int`, `float`
  or `bool`). It is folded into `compute_state_hash`. The handler is a shared
  singleton; never keep sim state on it.
- **State hash.** A unit adds `faction` and its `fstate` to the hash only when
  `faction != 0` or `fstate` is not empty. An all-Federation game therefore
  hashes exactly as it did before factions.
- **Random numbers** come from `SimRandom` with a key built from the sim tick
  and unit ids.
- **Limits of the hooks today.** A projectile whose shooter died before impact
  is resolved with a stand-in attacker: no `outgoing_damage`, no `on_kill`. For
  a missile or torpedo, `w` in `outgoing_damage` holds only `kind`,
  `damage_mul`, `bias_capital` and `bias_fighter`. Props run no hooks. A new
  projectile kind (plasma bolt) and point-defence traits (weak PD, Mirror PD)
  have no hook; those packages add their own code at the PD and projectile
  sites.

#### Draw seam

`ShipVisuals.draw_ship(canvas, faction, unit_type, carrier_class, pos, facing,
col, hull = 1.0, variant = "")` is the only call that draws a ship. A ship is
drawn by the first of these that applies:

1. **Its sprite**, found by `ShipVisuals.texture_for()` through
   `key_chain()`. The lookup and its cache exist; the texture draw step is not
   wired, because no file exists yet. Wire it in `draw_ship` when the first PNG
   lands (size table and side marker: `specs/sprite-assets.md` §2.2 and §3).
2. **Its faction's placeholder**: `draw_placeholder(...)` returning `true`.
3. **The Federation blip**: the canvas' own `_draw_federation_ship(unit_type,
   carrier_class, pos, facing, col, hull, variant)`. `TacticalView` and
   `LoadoutScreen` each have one; it calls the existing `_blip_*` / icon
   functions, which were not moved or changed.

Today every ship ends at step 3. `variant` is `""`, `stealth` or `decoy` and
only means something to the procedural blip.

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
(`WingData.type_label()`), and in the tactical view through `_hull_label(u)`:
the inspect panel, the wings panel, the primary-target line, and the
WINCHESTER and DAMAGED notifications. A Federation unit keeps the role key it
always showed.

#### Recipe: add to a faction package

- **A hull.** In `scripts/data/factions/<Faction>.gd`, return the role's
  `hull_def` from `hulls()`. Nothing else: every lookup already goes through
  `FactionHulls`. The role must be in the faction's roster in `Factions.gd`.
- **A trait.** Override the hook(s) in the same file. Keep per-unit state in
  `u.fstate`, seeded in `on_spawn`. Put the trait's numbers in `const`s. If no
  hook fits, add the call in `TacticalView.gd` behind `if u.traits != null:`
  and the no-op in `FactionBase.gd`.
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

Tests every faction package must add: registry integrity (every rostered role
resolves stats, weapons and a visual key), each trait in isolation, a determinism
replay with that faction on both sides, and a Federation regression (all
existing suites green).

## 6. Open points

- Carrier classes (Escort / Fleet / Super) keep their meaning for every
  faction. Each faction has one carrier sprite first; the Escort and Super
  variants are group B of `specs/sprite-assets.md`.
- Armory: faction weapons reuse the existing slot classes where they fit. A
  slot with no variants shows stock only.
- Pilot names and portraits per faction: not in this pass.
- Faction-specific missions or war-map behaviour: not in this pass.
