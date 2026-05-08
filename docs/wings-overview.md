# Wings — Overview

Roster, ordnance, loadout selection, armory, and order surface. Per-wing details (signature abilities, lineage, hardpoint specifics) live in `wing-abilities.md`.

## Wing Types

| Type | Blip | Slots | Role | Ordnance | Unlock |
|---|---|---|---|---|---|
| Scout | tiny dot+trail | 1 bay | Fleet sensor — finds the enemy first; ping ability | 8 missiles + 16 ammo | Start |
| Fighter | small triangle | 1 bay | Hellcat — sustained-cannon dogfighter | 6 missiles + 48 ammo | Start |
| Heavy Fighter | triangle+wings | 2 bays | Thunderbolt — committed strike, Dive Boost | 6 missiles + 80 ammo + 1 torpedo | Start |
| Bomber | blunt wide triangle | 2 bays | Broadsword — torpedo truck, Salvo ability | 8 torpedoes + 56 ammo | Start |
| Gunship | diamond+ticks | 2 bays | Flying Fortress — 360° screen, Flak Cloud | 8 missiles + 64 ammo | Start |
| Stealth Fighter | cross/plus dot | 1 bay | Excalibur — cloaked deep-strike infiltrator, Cloak ability | 4 missiles + 24 ammo + 1 torpedo | Shop 300 pts |
| Frigate | elongated diamond | 1 escort | Fletcher — anti-fighter picket, Point-Defense Surge | none (never dry) | Shop 700 pts |
| Destroyer | rect diamond | 2 escort | Shimakaze — long-range torpedo destroyer, Long Lance Salvo | none (never dry) | Shop 1100 pts |
| Cruiser | large rect+line | 3 escort | Plunkett — heavy bombardment battleship, Siege Mode | none (never dry) | Fleet Carrier, 2000 pts |

## Wing Ordnance

Each wing carries limited ordnance tracked in `TUnit` fields (`missiles`, `ammo`, `torpedoes`, and their `max_*` counterparts). Values set from `WING_ORDNANCE` table on spawn; refilled to max on hangar relaunch.

| Wing | Missiles | Ammo | Torpedoes |
|---|---|---|---|
| Scout | 8 | 16 | — |
| Fighter | 6 | 48 | — |
| Heavy Fighter | 6 | 80 | 1 |
| Bomber | — | 56 | 8 |
| Gunship | 8 | 64 | — |
| Stealth Fighter | 4 | 24 | 1 |
| Frigate/Destroyer/Cruiser | — | — | — (never dry, no carrier store draw) |

**Rearming depletes carrier stores** — on RTB docking, `_consume_carrier_ammo_on_dock()` charges:
- `RELOAD_ROCKETS = 0.05` per full missile reload (fraction of `GameManager.rockets`)
- `RELOAD_MUNITIONS = 0.03` per full ammo reload (fraction of `GameManager.munitions`)
- `RELOAD_TORPS = 0.06` per full torpedo reload (fraction of `GameManager.torpedoes`)
- `FUEL_COST_RTB = 0.01` fuel per RTB regardless of ordnance

Consumption is per-weapon — each hardpoint declares which counter it drains via the `ordnance` field (`"ammo" | "missile" | "torpedo" | "none"`). See `combat.md` for the per-type tables.

When dry (`_wing_is_dry()` — true only when *every* hardpoint cannot fire), the wing is automatically ordered to RTB and a "WINCHESTER" notification fires. The wing panel shows MSL/TORP/AMMO bars and a red WINCHESTER label when exhausted. The inspect tooltip also shows ordnance counts.

## Loadout System

`GameManager` holds two wing index arrays set by `LoadoutScreen`:
- `deployed_wing_indices` — wings that start the mission flying immediately
- `reserve_wing_indices` — wings that start docked in the hangar, launched on demand

`set_default_loadout()` pre-fills deployed with all operational wings up to bay capacity.

**LoadoutScreen** cycles each wing through three states on click:
- **DEPLOY** (green checkmark) — starts airborne
- **RESERVE** (anchor mark, yellow) — starts docked, can launch mid-mission
- **STANDBY** — not participating

Bay budget counts both deployed and reserve slots. At least one wing (deployed or reserve) required to launch.

**Wing shop** (SHOP tab on the right panel) — three sections:

*REFIT & UPGRADES* (top of shop):
- Refill missing craft: `60` pts per craft (only shown when wing is below `craft_count`)
- Model upgrade Obsolete→Outdated: `120` pts; Outdated→Current: `200` pts
- Capacity upgrade (+1 craft slot): `180` pts
- Replace KIA pilot: `80` pts (only shown when wing has no living pilot)

*FRAME MODS*:
- Buys mod ids once into `GameManager.owned_mods` (campaign-persistent inventory).
- Defined in `Weapons.MOD_DEFS` (7 mods: Armor Plating, Avionics Pkg, Ammo Store, Autoloader, Targeting AI, ECM Suite, Thrusters; cost 140–220 pts).
- Owned mods are then freely slotted/unslotted per wing in the ARMORY sub-screen — buying happens once, equipping is free.

*PURCHASE WINGS* (below):
- Buy new wings with `GameManager.score` points
- Costs: Scout 150, Fighter 250, Stealth Fighter 300, Heavy Fighter 400, Gunship 450, Bomber 500
- Purchase blocked when insufficient score or no free bay space (capitals use escort budget)
- Bought wing gets a fresh pilot, current model variant, random craft count from `STARTING_CRAFT`
- Auto-added to `deployed_wing_indices` if space allows; appears immediately in the roster

DebriefScreen no longer hosts a refit/upgrade panel — all between-mission spending happens in the LoadoutScreen shop.

## Wing Armory

A per-wing armory sub-screen is reachable from each non-capital wing row in `LoadoutScreen` (the `[ARMORY]` button between pilot info and the status tag). It owns the full screen while open; CANCEL/Esc reverts, APPLY commits and deducts the pending cost from `GameManager.score`.

Three columns:
- **Hardpoints** — one row per slot, in `WING_SLOT_CLASS` order. Each row shows the slot label (e.g. "Nose Cannon", "Rear Turret", "Turret FL") and class tag (`L_CANNON / M_CANNON / H_CANNON / MISSILE / TORPEDO`). Pending changes vs. snapshot pulse yellow.
- **Variant catalog** — variants of the selected slot's class with stat strip (RNG/RPM/DMG/vsCAP deltas), per-variant cost, and an OWNED/STOCK/N PTS tag. Stock variant is always free. Non-stock variants unlock **once globally per (slot_class, variant_id)** into `GameManager.owned_variants` (mirroring the `owned_mods` pattern); after that they can be freely equipped on any matching hardpoint on any wing without re-billing. Equipping the same unowned variant on multiple slots in one armory session deduplicates to a single charge on APPLY.
- **Frame mods + Pilot perks** — top half mods (max 2 slots, frame-bound; ids must already be in `GameManager.owned_mods`); bottom half pilot perks (gated by `rank_req` and consume `PilotData.perk_picks_available`).

Per-airframe slot classes (defined in `Weapons.WING_SLOT_CLASS`):

| Wing | Slot classes |
|---|---|
| Scout | L_CANNON, L_CANNON, MISSILE |
| Stealth Fighter | L_CANNON, L_CANNON, MISSILE, TORPEDO |
| Fighter | L_CANNON, L_CANNON, M_CANNON, M_CANNON, MISSILE |
| Heavy Fighter | 4× M_CANNON, 2× H_CANNON, MISSILE, TORPEDO, 2× L_CANNON (rear) |
| Bomber | 4× M_CANNON, 3× TORPEDO, 3× L_CANNON (rear + port + starboard turrets) |
| Gunship | 4× M_CANNON (FL/FR/RL/RR) + 2× MISSILE (omni) |

Variants overlay multiplicative tweaks (`range_mul`, `cd_mul`, `damage_mul`, optional `bias_capital_mul` / `bias_fighter_mul`) onto the base `WEAPONS_TABLE` entry — applied at spawn in `_apply_weapon_variants` for player wings only (enemies always fly stock). Stock variant is always index 0 of `Weapons.WEAPON_VARIANTS[slot_class]` with cost 0 and all multipliers 1.0.

Pilot perks (defined in `Weapons.PERK_DEFS`, applied at spawn in `_apply_wing_perks`):
- **Ace Pilot** (rank 1) — 15% crit chance for +50% damage on cannon hits
- **Dead-Eye** (rank 1) — +50% missile homing turn rate (baked into projectile dict)
- **Turn-Fighter** (rank 1) — flat +25% airframe turn rate
- **Hunter** (rank 4) — +30% damage vs capital ships
- **Iron Gut** (rank 5) — survives 1 wing loss this mission as WOUNDED instead of KIA
- **Veteran** (rank 5) — first salvo each mission costs no ordnance

Perk slots come from `PilotData.perk_slots()` (1 below rank 4, 2 at rank 4+); picks are awarded at ranks 1, 3, 5 via `perk_picks_available`. KIA pilots lose perks (the WingData reference goes null → `_des_pilot` returns null on load).

**TacticalView wings panel** (top-left, always visible):
- Shows all wings (airborne and docked) with HP bar and status in each row
- Airborne wings show current order on the right; docked wings show rearm countdown or "READY"
- Click a row to select that wing
- Selecting a docked wing shows the bottom bar with HP, rearm progress bar, and `[LAUNCH]`
- `[LAUNCH]` is only clickable when `dock_timer <= 0` (rearm complete)
- Wings that RTB compute `dock_timer = REARM_TIME + damage * REPAIR_TIME_SCALE`
  - `REARM_TIME = 12 s` — base time at full health (ordnance reload only)
  - `REPAIR_TIME_SCALE = 48 s` — extra seconds per 100 % damage (max ~60 s total)
- Hull repairs linearly back to 1.0 over the full dock duration (`repair_rate = damage / dock_timer`)
- Reserve wings that start docked begin with `dock_timer = 0` (immediately launchable)

## Wing Orders

| Key | Order | Behaviour |
|---|---|---|
| 1 | ESCORT | Fly formation around carrier |
| 2 | INTERCEPT | Attack nearest **visible** destroyer/frigate; orbit last-known position if none visible |
| 3 | STRIKE | Attack assigned/primary target; navigate to last-known position if in fog; orbit when arrived |
| 4 | PATROL | Lazy orbit around assigned point |
| 5 | RTB | Return to carrier and dock |
| 6 | SCOUT | Wide sweep (radius 400); RECON wings retreat from any enemy closer than `SCOUT_SAFE_DIST = 520` |

Right-clicking on a friendly wing opens the **order rosette** at the cursor — a 6-slice radial menu (slice indices match `WingOrder` enum, so labels arc clockwise from top: ESCORT/ATTACK/STRIKE/PATROL/RECALL/RECON). Drag onto a slice and release to issue; Esc cancels. Hotkeys 1-6 remain bound and work without opening the rosette.
