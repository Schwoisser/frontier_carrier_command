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

### 1.4 Canticle (`CAN`) — shielded host

A theocratic host of client peoples led by a priest caste. Slow, heavy, and
dangerous while its hierarchy stands.

- **Strengths**
  - **Aegis shields:** every ship carries a shield worth 35 % of its hull
    (50 % on capitals and the carrier). Damage hits the shield first. It starts
    recharging after 4 s without damage and refills over 6 s.
  - **Plasma:** guns fire visible bolts, not hitscan shots. Damage ×1.4, and
    ×1.25 more against capitals.
  - **Massive capitals:** hull points ×1.25 on capitals and the carrier.
  - **Zeal:** small craft within 900 px of a friendly Canticle capital or
    carrier get +15 % attack.
- **Weaknesses**
  - Bolts are slow and can be dodged: poor against agile craft.
  - A shield that breaks stays down for 10 s before it starts recharging.
  - Missiles and torpedoes deal ×1.5 damage to shields.
  - **Rout:** when a Canticle carrier or cruiser dies, its side's small craft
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
- **Colour still means side, not faction.** Blips stay green / teal / red by
  relationship to the viewer. Factions are told apart by silhouette and by the
  faction tag in panels.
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
  roster and in the seat (`faction` key). Bots take their side's first human's
  faction, or a seeded pick if the side has no human.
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
- **Blips.** One draw file per faction (`scripts/render/…`), dispatched by
  `(faction, role)` from the existing blip functions, usable from both the
  tactical view and the loadout/shop screen. Geometry is specified in
  `SPRITES.md` (new section per faction) first, then mirrored into `draw_*`
  calls with the existing `_svg_pt` mapping.
- **Off-screen combat** (`AbstractCombat`) weighs fleets by faction so a battle
  resolves about the same with or without a human present.

## 5. Work packages

| # | Package | Depends on |
|---|---|---|
| F0a | **Sim foundation:** `faction` on units, wings, battle specs and saves; faction-aware lookups; trait hook points; blip dispatch; faction-aware shop, starting roster, NPC fleets and hangars. Federation only, zero behaviour change. | contract |
| F0b | **Choosing a faction:** new-campaign screen, match setup, lobby picker and roster sync, seats, bot faction, faction tag in the HUD and panels. | contract |
| F1 | **Cave Cats:** data file, traits (claws, pounce, blood scent, dark-sight, weak PD), 8 blips, tests. | F0a |
| F2 | **Lyceum:** data file, traits (beams, focus, sensors, research, slow turnaround, Mirror point defence), 9 blips, tests. | F0a |
| F3 | **Canticle:** data file, traits (aegis, plasma bolts, zeal, rout), 8 blips, tests. | F0a |
| F4 | **Balance and integration:** headless faction-duel tool (equal-cost bot fleets, N seeds, win-rate table for all six pairings), `AbstractCombat` weights, bot purchases, docs, `mp_match_test` with mixed factions. | F1–F3 |

Tests every faction package must add: registry integrity (every rostered role
resolves stats, weapons and a blip), each trait in isolation, a determinism
replay with that faction on both sides, and a Federation regression (all
existing suites green).

## 6. Open points

- Carrier classes (Escort / Fleet / Super) keep their meaning for every
  faction; each faction has one carrier silhouette scaled by class.
- Armory: faction weapons reuse the existing slot classes where they fit. A
  slot with no variants shows stock only.
- Pilot names and portraits per faction: not in this pass.
- Faction-specific missions or war-map behaviour: not in this pass.
