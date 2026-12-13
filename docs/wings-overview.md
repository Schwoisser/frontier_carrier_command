# Wings — Overview

Roster, ordnance, loadout, armory, and orders. For per-airframe role / lineage / signature ability, see `wing-abilities.md`. For hardpoint detail (slot classes, arcs, variants), see `combat.md`. For the in-mission wings panel (HP bar, dock countdown, LAUNCH), see `tactical-ui.md`.

`SPRITES.md` is the source of truth for blip silhouettes — combine that with the airframe sections in `wing-abilities.md` for the full lookup.

**Tactical-view representation.** A small-craft wing spawns as `WingData.max_craft` independent TUnits in `_units` (5 craft per wing for every small-craft airframe), all sharing one `wing_idx`. `craft_idx == 0` is the wing leader and runs the order state machine; followers (`craft_idx > 0`) fly a V-formation slot relative to the leader except when the wing has a real combat target, at which point each craft independently picks its own enemy via `EnemyAI.pick_enemy_wing_target` and engages opportunistically. Total wing DPS is preserved — per-craft `attack_power = WING_STATS[type][1] / max_craft` — so a full 5-craft wing matches today's damage and visible attrition (4/5, 3/5 …) thins it linearly. Capitals (FRIGATE / DESTROYER / CRUISER, `FIXED_CRAFT == 1`) remain single TUnits.

**Order propagation.** Right-click rosettes, hotkeys 1–6, and panel selection commit on the leader (`_resolve_to_leader` normalises any follower click onto it); nothing is copied onto followers — `EnemyAI.move_follower` reads the leader's `order` / `strike_target_id` / `waypoints` off the leader unit each tick. If the leader dies, the lowest live `craft_idx` is promoted **in place** by `_wing_leader(wing_idx, team)`, which rewrites the survivor's `craft_idx` to 0 so every later call returns the same unit; there is no separate promotion function.

> **`_wing_leader` writes — render code must call `_wing_leader_peek` instead.** `craft_idx` selects which branch of the wing state machine a craft runs, so promoting from a draw pass would put sim state on a per-client schedule: a hidden instance never draws and so would promote on a different tick than the instance that does, or never. `_wing_leader_peek` is the identical lookup with the promotion write removed. Sim paths promote; draw / HUD paths only observe.

**In-sector craft loss is permanent for that engagement.** A craft killed in combat is despawned immediately (`CombatResolution.apply_damage` → `TacticalView._on_unit_killed` → `_spawn_explosion`); RTB/dock/relaunch does not respawn it. Docking at a friendly base **always fully refills** lost craft for free (`TacticalView._replenish_commander_at_base` → `GameManager.replenish_roster_at_base` → `_replenish_wings(1.0)`), regardless of supply tier — a friendly base is a full resupply. (The loadout/shop overlay still has a paid per-craft refill row, but it only surfaces when a wing is below fixed size, which a base dock has already corrected.)

## Wing Roster

Stats below are read from `WING_STATS` in `scripts/sim/UnitFactory.gd` (`TacticalView` keeps a `const WING_STATS = UnitFactory.WING_STATS` alias, so the old name still resolves). **Def is evasion** — a 0–1 hit-chance penalty stat. Smaller / more agile airframes have higher values; capitals have low values because they're easy to hit. See `combat.md` § Damage Formula for how the evasion stat folds into cannon hit chance and missile/torpedo dodge rolls.

| Type | Slots | Speed | Atk | Def | Turn | Detect | Role | Unlock |
|---|---|---|---|---|---|---|---|---|
| Scout            | 1 bay   | 260 | 0.25 | 0.65 | 4.00 | 1000 | Sensor lead — Active Ping | Start |
| Fighter          | 1 bay   | 175 | 0.55 | 0.50 | 3.70 | 500  | Sustained-cannon dogfighter | Start |
| Heavy Fighter    | 2 bays  | 145 | 0.72 | 0.40 | 3.00 | 500  | Boom-and-zoom strike — Dive Boost | Start |
| Bomber           | 2 bays  | 120 | 1.30 | 0.30 | 2.00 | 500  | Torpedo truck — Salvo | Start |
| Gunship          | 2 bays  | 100 | 0.65 | 0.32 | 2.20 | 500  | 360° defensive screen — Flak Cloud | Start |
| Stealth Fighter  | 1 bay   | 270 | 0.45 | 0.60 | 4.20 | 800  | Cloaked deep-strike — Cloak | Shop 300 pts |
| Frigate          | 1 escort| 92  | 0.55 | 0.25 | 0.90 | 620  | AA picket — Point-Defense Surge | Shop 700 pts |
| Destroyer        | 2 escort| 72  | 0.72 | 0.15 | 0.55 | 500  | Long-range torpedo — Long Lance Salvo | Shop 1100 pts |
| Cruiser          | 3 escort| 32  | 1.10 | 0.08 | 0.35 | 500  | Heavy bombardment — Siege Mode | Fleet Carrier AND 2000 pts |

`Slots` is bay budget for small craft, escort budget for capitals — capitals don't compete with small craft for bays.

A `SHUTTLE` type also exists in code (`WingData.gd:14`, used for the resupply transport) but is not a buyable wing and does not appear in the roster.

## Wing Ordnance

Each wing carries limited ordnance tracked in `TUnit` fields (`missiles`, `ammo`, `torpedoes`, plus `max_*`). Values come from `Weapons.WING_ORDNANCE` on spawn; refilled to max on hangar relaunch.

| Wing | Missiles | Ammo | Torpedoes |
|---|---|---|---|
| Scout            | 8 | 16 | — |
| Fighter          | 6 | 48 | — |
| Heavy Fighter    | 6 | 80 | 1 |
| Bomber           | — | 56 | 8 |
| Gunship          | 8 | 64 | — |
| Stealth Fighter  | 4 | 24 | 1 |
| Frigate / Destroyer / Cruiser | — | — | — |

**Capitals never go dry.** Why: they're meant to project sustained presence — running out of cannon ammo on a bombardment cruiser would feel arbitrary. Capital hardpoints declare `ordnance: "none"` and never decrement carrier stores.

**Rearming depletes carrier stores** — on RTB docking, `_consume_carrier_ammo_on_dock()` charges:

- `RELOAD_ROCKETS = 0.05` per fully-spent missile magazine (5% of `GameManager.rockets`, scaled by `m_frac` = how much of the magazine was actually used)
- `RELOAD_MUNITIONS = 0.03` per fully-spent ammo magazine
- `RELOAD_TORPS = 0.06` per fully-spent torpedo magazine
- `FUEL_COST_RTB = 0.01` flat fuel per RTB regardless of ordnance spent

A wing that docks with a half-empty magazine pays half the listed cost. Each hardpoint declares which counter it drains via the `ordnance` field (`"ammo" | "missile" | "torpedo" | "none"`); see `combat.md` for the per-weapon mapping.

**WINCHESTER** — fighter brevity for "all weapons expended". `_wing_is_dry()` returns true only when *every* hardpoint cannot fire — ordnance dry on the only counter it draws from. (Cooldowns don't count as dry; a wing on cooldown will fire again soon.) When dry, the wing is auto-ordered RTB and the WINCHESTER notification fires; the wing panel shows MSL/TORP/AMMO bars and a red WINCHESTER label.

## Loadout

`GameManager` holds two **persistent** index arrays (saved v10), edited in the in-tactical loadout overlay:

- `deployed_wing_indices` — wings that should be flying (auto-scrambled)
- `reserve_wing_indices` — wings that should be docked, launched on demand

`set_default_loadout()` pre-fills DEPLOY with all operational wings up to bay capacity.

The **loadout overlay** (`LoadoutScreen`, opened via the SHOP button when the carrier is parked at a friendly base — `_carrier_at_friendly_base()`) cycles each wing through three states on click:

- **DEPLOY** (green check) — should be airborne
- **RESERVE** (yellow anchor) — should be docked, launchable on demand
- **STANDBY** — not participating

Bay budget counts both DEPLOY and RESERVE. At least one wing (deployed or reserve) is required.

**No pre-mission scene step.** The persistent-tactical-hub refactor removed the discrete BRIEFING→LOADOUT→TACTICAL scene swaps. The loadout overlay is hosted on a child `CanvasLayer` and emits `closed(launched)` instead of swapping scenes. On LAUNCH close, `TacticalView._reconcile_wings_to_loadout()` makes the live sector match the chosen states: DEPLOY wings launch (spawning their craft airborne if freshly bought), RESERVE wings spawn/dock, STANDBY wings dock if already live (never spawn — STANDBY is docked-and-not-scrambled, same on-map state as RESERVE, distinguished only by exclusion from the deploy set). A BACK close cancels with no reconcile. Counts only ever grow (a carrier upgrade adds bays), so no live wing is ever stranded.

**Wing hulls heal on docking at a friendly base — free.** A damaged wing that docks within `DOCK_RADIUS` of the base station triggers `TacticalView._replenish_commander_at_base` → `GameManager.replenish_roster_at_base` once per dock (heals hulls, **fully refills lost craft** regardless of supply tier, ticks wound timers, runs model maintenance). **KIA pilot replacement stays supply-gated** — `_replenish_wings` only auto-assigns a replacement pilot when the supply-tier rate exceeds 0.3 (tiers 3–4), so at low supply a dead pilot still needs the paid shop slot. The carrier HULL is **not** healed this way — carrier repair is drydock-only (the DRYDOCK action, which costs war ticks). The loadout/shop overlay is reached at the same friendly base.

## Wing Shop

Right-panel shop tab in the in-tactical loadout/shop overlay (`LoadoutScreen`, reached via the SHOP button while parked at a friendly base — not a standalone pre-mission screen, not DebriefScreen). Three sections.

**Wing size is fixed.** Every small-craft wing flies as a flight of 5; capital wings are single hulls. There is no capacity upgrade — losses are restored only by refilling.

**REFIT & UPGRADES** (top):

- Refill missing craft: `60` pts per craft (only shown when wing is below its fixed size)
- Model upgrade Obsolete → Outdated: `120` pts; Outdated → Current: `200` pts
- Replace KIA pilot: `80` pts — surfaced only when `WingData.pilot` is null. The KIA path must null the pilot reference for this row to appear (currently the case via wing-loss bookkeeping).
- Replace KIA captain (capital wings): `200` pts — surfaced only when `WingData.pilot` (the captain reference) is null; senior officers don't come cheap.

**FRAME MODS**:

- Buy mod ids once into `GameManager.owned_mods` (campaign-persistent inventory).
- 7 mods in `Weapons.MOD_DEFS` (cost 140–220 pts): Armor Plating, Avionics Pkg, Ammo Store, Autoloader, Targeting AI, ECM Suite, Thrusters.
- Once owned, mods slot/unslot per wing freely in the ARMORY sub-screen — buying happens once, equipping is free.

**PURCHASE WINGS**:

- Buy new wings with `GameManager.score`.
- Costs: Scout 150, Fighter 250, Stealth Fighter 300, Heavy Fighter 400, Gunship 450, Bomber 500, Frigate 700, Destroyer 1100, Cruiser 2000.
- Blocked when score is insufficient or no free slot (small craft → bay budget; capitals → escort budget).
- New wing gets a fresh pilot (or captain, for capitals), the supply-tier-current model variant, full craft count from `WingData.FIXED_CRAFT` (5 for small craft, 1 for capitals).
- Auto-added to `deployed_wing_indices` if space allows.

All wing/refit/mod spending happens in this overlay; it is the only shop surface (reached at any friendly base).

## Wing Armory

A per-wing armory sub-screen is reachable from each wing row in `LoadoutScreen` (the `[ARMORY]` button between pilot info and the status tag). **Both small craft and capitals have armory access** — capitals pick from `CAP_*` variant classes, small craft pick from `L_CANNON / M_CANNON / H_CANNON / MISSILE / TORPEDO` classes (slot lists in `combat.md`). The armory owns the full screen while open; CANCEL/Esc reverts, APPLY commits and deducts the pending cost from `GameManager.score`.

Three columns:

1. **Hardpoints** — one row per slot, in `WING_SLOT_CLASS` order (matches the order in `WEAPONS_TABLE`). Each row shows the slot label (e.g. "Light Cannon", "Rear Turret", "Turret FL") and class tag. Labels come from `Weapons.WING_SLOT_LABEL`, which sits beside `WING_SLOT_CLASS` so the two cannot drift; a faction hull with its own slot layout (`FactionHulls.slot_classes`) gets labels derived per class instead of the Federation's authored row. Pending changes pulse yellow vs the snapshot.
2. **Variant catalog** — variants of the selected slot's class. Each row shows a stat strip (RNG / RPM / DMG / vsCAP / TURN — multiplicative deltas from stock; `1.30×` reads as +30%; TURN appears on torpedo variants and reflects `torpedo_turn_mul`), per-variant cost, and an OWNED/STOCK/N PTS tag. Stock variant is always free.
3. **Frame mods + Pilot perks** — top half: mods (max 2 slots, frame-bound; ids must already be in `GameManager.owned_mods`). Bottom half: pilot perks (capitals show captain perks instead) — gated by `rank_req` and consume `PilotData.perk_picks_available`.

**Variant unlock model** — non-stock variants unlock **once per `(slot_class, variant_id)`** into `GameManager.owned_variants` (campaign-persistent, mirrors `owned_mods`). After unlock, equip on any matching hardpoint on any wing for free. Equipping the same unowned variant on multiple slots in one armory session deduplicates to a single charge on APPLY.

**Pilot perks** (`Weapons.PERK_DEFS`, applied at spawn in `UnitFactory.apply_wing_perks`):

- **Ace Pilot** (rank 1) — 15% crit chance for +50% damage on cannon hits
- **Dead-Eye** (rank 1) — +50% missile homing turn rate (baked into projectile dict)
- **Turn-Fighter** (rank 1) — flat +25% airframe turn rate
- **Hunter** (rank 4) — +30% damage vs capital ships
- **Iron Gut** (rank 5) — survives 1 wing loss this mission as WOUNDED instead of KIA. One use per mission, does *not* refresh on RTB+relaunch.
- **Veteran** (rank 5) — +15% cannon hit chance (cannons only; missiles/torpedoes unaffected). Stacks on top of the base 75% cannon hit chance — see `combat.md` accuracy mechanic.

Perk slots come from `PilotData.perk_slots()` (1 below rank 4, 2 at rank 4+). A new pilot starts with 1 pick (constructor default). Additional picks are awarded on rank-up at ranks 3 and 5 via `gain_xp`. A pilot at rank 5 has 2 slots and 3 picks accumulated — the extra pick is wasted unless the system grows a third slot tier later. KIA pilots lose perks (the WingData reference goes null → `_des_pilot` returns null on load).

For captain perks (capital wings), see `capital-wings.md` § Captain System.

## Wing Orders

| Key | Order  | Behaviour |
|---|---|---|
| 1 | ESCORT  | Fly formation around carrier |
| 2 | ATTACK  | Attack nearest visible enemy capital — priority Frigate / Destroyer first, falling through to Cruiser / Support Carrier / Carrier if no D/F is visible. Orbit last-known position if everything's in fog. |
| 3 | STRIKE  | Attack the assigned target (right-click an enemy → STRIKE). Hotkey alone strikes the primary mission target. Navigate to last-known position if target is in fog; orbit when arrived. |
| 4 | PATROL  | Lazy orbit around an assigned waypoint (right-click empty space → PATROL). Hotkey alone patrols around the carrier. |
| 5 | RECALL  | Return to carrier and dock. |
| 6 | RECON   | Wide sweep around an assigned waypoint (right-click empty space → RECON, radius 400). Stealth Fighter / Scout retreat from any enemy closer than `SCOUT_SAFE_DIST = 700` so they don't blunder into combat — the standoff clears the longest enemy sensor (the frigate picket, 620) and stays inside the airframe's own. Hotkey alone sweeps around the carrier. |

A 7th order, **WAYPOINT** (panel tag `WPT`), exists but has no hotkey — it's committed by left-clicking empty space with a wing selected.

**Right-click on a friendly wing** opens the **order rosette** at the cursor — a 6-slice radial menu, labels arc clockwise from top (ESCORT / ATTACK / STRIKE / PATROL / RECALL / RECON). Drag onto a slice and release to issue. Esc cancels.

**Right-click on an enemy** opens the inspect tooltip only (no rosette).

**Right-click on empty space** begins a camera pan.

Hotkeys 1–6 commit immediately whether or not the rosette is open; if the rosette is open when a hotkey is pressed, the hotkey commits the order and closes the rosette.
