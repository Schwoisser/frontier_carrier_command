# Frontier Carrier Command

Real-time strategy, top-down 2D. Abstract radar/blip aesthetic — fully procedural, no art assets. Godot 4.6, GDScript.

## Visual Style

All rendering via Godot `draw_*` API (no sprites, no textures). Monochrome radar aesthetic: dark background, geometric blips, dashed route lines. Do not add image assets or scene-based nodes for visuals.

The blip geometry, palette, and effect rules are specified in `SPRITES.md` and visualised in `Frontier Carrier Command Sprites.html` (a Claude-Design-generated SVG sprite sheet). When adding or revising a blip, mirror the SVG geometry from that sheet directly into `draw_*` calls — the sheet is the design source of truth, but rendering stays procedural.

## Core Loop

```
BASE → BRIEFING → LOADOUT → JUMP → TACTICAL → DEBRIEF → BASE
```

Carrier upgrade is offered as a conditional UPGRADE tab inside `LoadoutScreen` (alongside LOADOUT/SHOP) whenever `GameManager.can_upgrade_carrier()` returns true. There is no standalone upgrade screen — the player accepts or skips the upgrade in the same pre-mission screen.

## Autoloads

| Singleton | Purpose |
|---|---|
| `GameManager` | Global state, carrier stats, wings, scene transitions, score |
| `WarStateManager` | Dynamic war simulation, sector map, supply tier |
| `MissionGenerator` | Generates `MissionData` from war state |
| `SectorMapGenerator` | Procedural sector map (syllable names, adjacency graph) |
| `SaveManager` | JSON save/load (`user://save.json`) |
| `SoundManager` | Procedural audio via `AudioStreamGenerator` — no audio files |

## Scene / Script Map

| Scene | Script | Role |
|---|---|---|
| `Main.tscn` | `Main.gd` | State machine, fade overlay, scene swaps |
| `BaseScreen.tscn` | `BaseScreen.gd` | War map, resources, mission accept, NEW GAME |
| `BriefingScreen.tscn` | `BriefingScreen.gd` | Sector zoom, blips, objectives, launch |
| `LoadoutScreen.tscn` | `LoadoutScreen.gd` | Wing selection (DEPLOY/RESERVE/STANDBY), bay budget |
| `JumpTransition.tscn` | `JumpTransition.gd` | 2.5 s hyperspace animation |
| `TacticalView.tscn` | `TacticalView.gd` | Real-time RTS combat (main gameplay) |
| `DebriefScreen.tscn` | `DebriefScreen.gd` | Mission debrief and war update (refit/shop lives in LoadoutScreen) |
| *(node)* | `WarMapDisplay.gd` | Reusable war map renderer (used by BaseScreen) |

## Data Classes

| Class | File | Notes |
|---|---|---|
| `SectorData` | `scripts/data/SectorData.gd` | `enum SectorControl {FRIENDLY, CONTESTED, ENEMY}` |
| `MissionData` | `scripts/data/MissionData.gd` | `enum MissionType` is the canonical source |
| `WingData` | `scripts/data/WingData.gd` | Wing type, bay index, craft count, pilot ref |
| `PilotData` | `scripts/data/PilotData.gd` | Name, callsign, kills, XP, skill, status |

## Sector Map

- Procedurally generated per campaign; syllable-combinator names
- HQ anchored at one end, enemy origin at other
- Sectors connected by jump-range proximity (adjacency graph)
- Campaign sizes: Small 15–20, Medium 30–40, Large 50–60

## War Simulation

Sector fleets are the source of truth. Each `SectorData` carries
`enemy_fleet` and `friendly_fleet` dicts (`frigates / destroyers / cruisers /
carriers`); `enemy_strength` / `friendly_strength` are *derived only* via
`recompute_strength()` (weights F×1, D×2, C×4, K×6). No code path writes the
strength floats directly.

**Per-sector soft cap** (`SectorData.garrison_cap()`):

```
caps = {
	frigates:   strategic_value * 2,
	destroyers: strategic_value,
	cruisers:   max(0, strategic_value - 1),
	carriers:   1 if strategic_value >= 4 else 0,
}
# HQ / enemy_origin: +1 cruiser, ensure at least 1 carrier slot
```

**Per-tick production** (`WarStateManager._produce_fleets()`): every
controlled sector gets `production_points = strategic_value * 2`. Spent
cheapest-first against under-cap classes using
`{frigates:1, destroyers:2, cruisers:4, carriers:8}`. Contested sectors
produce nothing. SV1 sectors fill their 2-frigate cap in one tick and a
destroyer the next; SV4–5 sectors saturate cheaper classes first then
eventually produce a carrier (cost 8) once they free a 10-pt budget.

**Migration** (`_migrate_to_front()`): for each contested sector, every
adjacent same-side sector with at least 1 frigate transfers 1 frigate
forward (one transfer per donor per tick). Only frigates migrate — capitals
stay anchored.

**Mission casualties** feed back via
`WarStateManager.apply_mission_kills(sector_idx, killed)`, called by
`GameManager.return_to_base(hull, sector_idx, enemy_killed)` *before* the
war tick. `TacticalView` increments `_enemy_killed_by_class` whenever an
enemy capital dies (mapped via `_ENEMY_TYPE_TO_CLASS`). The dict is also
stashed in `debrief_data["enemy_killed"]` for DebriefScreen's "ENEMY
DESTROYED" stat row.

Tick order each war tick: `_produce_fleets` → `_migrate_to_front` →
`_resolve_pressure` (flip eval) → `_recompute_supply_tier` → `_check_hq`.

- Ticks on `return_to_base()` — tick count scales with carrier hull damage
  - 90–100% hull → 1 tick, 60–89% → 2, 30–59% → 4, <30% → 7
- Sectors flip when one side's strength exceeds the other × `FLIP_RATIO` (1.8)
- `supply_tier` derived from sectors held; affects replacement model quality
- Losing HQ sector = game over

`enemy_fleet` / `friendly_fleet` are persisted by `SaveManager` (v2 schema);
strength floats are recomputed on load and not written.

## Carrier Progression

| Class | Bays | Escort slots | Attack | Defense | Unlock |
|---|---|---|---|---|---|
| Escort Carrier | 6 | 2 | 0.45 | 0.75 | Start |
| Fleet Carrier | 8 | 4 | 0.60 | 0.82 | 10 missions |
| Supercarrier | 12 | 6 | 0.80 | 0.90 | 20 missions |

Threshold: `missions_succeeded >= 10 * (carrier_class + 1)`

Bays house small craft (Scout/Fighter/HF/Bomber/Gunship/Shuttle/Recon).
Escort slots house capital ships (Frigate/Destroyer/Cruiser) that fly
alongside the carrier and are tracked by `GameManager.carrier_escort_count()`
and `WingData.ESCORT_SLOTS`.

## Wing Types

| Type | Blip | Slots | Role | Ordnance | Unlock |
|---|---|---|---|---|---|
| Scout | tiny dot+trail | 1 bay | Recon, reveals stealth | 4 missiles + 12 ammo | Start |
| Fighter | small triangle | 1 bay | Anti-fighter, missiles | 8 missiles + 20 ammo | Start |
| Heavy Fighter | triangle+wings | 2 bays | Dual role | 10 missiles + 24 ammo | Start |
| Bomber | blunt wide triangle | 2 bays | Anti-capital, torpedoes | 6 torpedoes + 16 ammo | Start |
| Gunship | diamond+ticks | 2 bays | Suppression, area denial | 36 ammo | Start |
| Shuttle | rounded square | 1 bay | Utility | none (never fires) | Start |
| Recon | cross/plus dot | 1 bay | Long-range scout, stays outside sensor range | 6 missiles + 14 ammo | Shop 300 pts |
| Frigate | elongated diamond | 1 escort | Escort capital, anti-fighter screen | none (never dry) | Shop 700 pts |
| Destroyer | rect diamond | 2 escort | Escort capital, anti-wing firepower | none (never dry) | Shop 1100 pts |
| Cruiser | large rect+line | 3 escort | Heavy escort | none (never dry) | Fleet Carrier, 2000 pts |

## Capital Ship Types (enemy)

- **Frigate** — dashed/flickering blip, fast, fragile, stealth mode
- **Destroyer** — small diamond, medium, anti-fighter
- **Cruiser** — large square, slow, heavy
- **Carrier** — large square+cross, very slow, high hull

## Wing Ordnance

Each wing carries limited ordnance tracked in `TUnit` fields (`missiles`, `ammo`, `torpedoes`, and their `max_*` counterparts). Values set from `WING_ORDNANCE` table on spawn; refilled to max on hangar relaunch.

| Wing | Missiles | Ammo | Torpedoes |
|---|---|---|---|
| Scout | 4 | 12 | — |
| Fighter | 8 | 20 | — |
| Heavy Fighter | 10 | 24 | — |
| Bomber | — | 16 | 6 |
| Gunship | — | 36 | — |
| Shuttle | — | — | — |
| Recon | 6 | 14 | — |
| Frigate/Destroyer/Cruiser | — | — | — (never dry, no carrier store draw) |

**Rearming depletes carrier stores** — on RTB docking, `_consume_carrier_ammo_on_dock()` charges:
- `RELOAD_ROCKETS = 0.05` per full missile reload (fraction of `GameManager.rockets`)
- `RELOAD_MUNITIONS = 0.03` per full ammo reload (fraction of `GameManager.munitions`)
- `RELOAD_TORPS = 0.06` per full torpedo reload (fraction of `GameManager.torpedoes`)
- `FUEL_COST_RTB = 0.01` fuel per RTB regardless of ordnance

Consumption is per-weapon — each hardpoint declares which counter it drains via the `ordnance` field (`"ammo" | "missile" | "torpedo" | "none"`). See **Hardpoints / Firing Arcs** below for the per-type tables.

When dry (`_wing_is_dry()` — true only when *every* hardpoint cannot fire), the wing is automatically ordered to RTB and a "WINCHESTER" notification fires. The wing panel shows MSL/TORP/AMMO bars and a red WINCHESTER label when exhausted. The inspect tooltip also shows ordnance counts.

## Hardpoints / Firing Arcs

Combat is per-frame, projectile-aware. There is no `_resolve_combat()` 1Hz tick — `_update_weapons(delta)` ticks each hardpoint individually and `_advance_projectiles(delta)` flies missiles/torpedoes. The `COMBAT_INTERVAL` constant is gone.

Every spawned unit (wing, capital, station, enemy) gets its `weapons: Array` populated from `WEAPONS_TABLE` (`scripts/ui/TacticalView.gd`). Each entry is a dict:

```
{
	kind: "cannon" | "missile" | "torpedo",
	ordnance: "ammo" | "missile" | "torpedo" | "none",
	arc_center: float,      # rad offset from facing (0 = fore, ±PI/2 = beam, PI = aft)
	arc_half: float,        # half-angle (radians); >= PI = omni
	range: float,
	cd_max: float, cd: float,
	damage_mul: float,      # multiplier on the attack roll
	bias_capital: float,    # >1 favors capital targets (default 1.0)
	bias_fighter: float,    # >1 favors small-craft targets (default 1.0)
	hp_x, hp_y: float,      # SVG-space mount point for muzzle/projectile origin
}
```

Standard arc constants: `ARC_NARROW` (12.5°, fighter cannon), `ARC_MISSILE` (17.5°), `ARC_QUARTER` (30°, capital fore/aft), `ARC_BROAD` (45°, capital broadside), `ARC_REAR` (90°, wing rear turret = 180° rear coverage), `ARC_OMNI` (≥π, no blind spot).

| Unit | Hardpoints |
|---|---|
| Scout | nose cannon (fore narrow), nose missile |
| Fighter | nose cannon, nose missile |
| Heavy Fighter | nose cannon, nose missile, **rear turret** (180° rear) |
| Bomber | **heavy fore cannon** (`bias_capital 1.6`), nose torpedo, **rear turret** (`bias_fighter 1.5`) |
| Gunship | 4× omni cannon turrets |
| Shuttle | none |
| Recon | nose cannon, nose missile |
| Frigate (player + enemy) | fore cannon (45° half) + aft cannon (45° half) — broadside blind |
| Destroyer (player + enemy) | fore (30°), port (45°), starboard (45°), aft (30°) — full ring |
| Cruiser (player + enemy) | fore, aft, 2× port, 2× starboard (all 30–45° half) — long range, heaviest coverage |
| Enemy carrier | fore, aft, port, starboard (all 30° half) — large diagonal blind spots |
| Player carrier / station | 4× omni turrets |

**Cannon (hitscan):** resolves damage immediately when the target is in `arc + range`, spawns a fading tracer line in `_tracers`. **Missile (simulated):** spawns into `_projectiles`, homes at `MISSILE_TURN = 3.0 rad/s` toward the target id, ttl 1.8 s, hit radius 14 px. **Torpedo:** straight-line, slow (230 px/s), ttl 3.0 s, hit radius 16 px, no homing.

Friendly attackers can only target enemies in `_visible_enemy_ids` (fog of war respected); enemies always see friendlies. Carrier/station/transport/escort hardpoints have `ordnance: "none"` and never deplete carrier stores.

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

**Wing shop** (SHOP tab on the right panel) — two sections:

*REFIT & UPGRADES* (top of shop):
- Refill missing craft: `60` pts per craft (only shown when wing is below `craft_count`)
- Model upgrade Obsolete→Outdated: `120` pts; Outdated→Current: `200` pts
- Capacity upgrade (+1 craft slot): `180` pts
- Replace KIA pilot: `80` pts (only shown when wing has no living pilot)

*PURCHASE WINGS* (below):
- Buy new wings with `GameManager.score` points
- Costs: Scout 150, Shuttle 200, Fighter 250, Gunship 450, Heavy Fighter 400, Bomber 500
- Purchase blocked when insufficient score or no free bay space (capitals use escort budget)
- Bought wing gets a fresh pilot, current model variant, random craft count from `STARTING_CRAFT`
- Auto-added to `deployed_wing_indices` if space allows; appears immediately in the roster

DebriefScreen no longer hosts a refit/upgrade panel — all between-mission spending happens in the LoadoutScreen shop.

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

Right-clicking on a friendly wing opens the §16 **order rosette** at the cursor — a 6-slice radial menu (slice indices match `WingOrder` enum, so labels arc clockwise from top: ESCORT/ATTACK/STRIKE/PATROL/RECALL/RECON). Drag onto a slice and release to issue; Esc cancels. Hotkeys 1-6 remain bound and work without opening the rosette.

## Movement Physics

All units carry momentum. Each `TUnit` has `velocity: Vector2`, `accel: float` (units/s²), and `turn_rate: float` (rad/s). `_steer_toward(unit, dest, delta)` rotates `facing` toward the destination at most `turn_rate * delta`, ramps `velocity` toward `Vector2.RIGHT.rotated(facing) * speed` at `accel * delta`, then integrates `position`. There is no separate "set facing instantly" path — every facing change goes through `_rotate_toward` which respects the cap.

Per-class `accel` and `turn_rate` live in `WING_STATS` (`[speed, atk, def, range, accel, turn_rate]`) and `ENEMY_STATS` (`[speed, atk, def, range, detect, patrol_radius, accel, turn_rate]`). Wings turn fast (3–4 rad/s), capitals are sluggish (frigate 0.7, cruiser 0.35, carrier 0.15–0.18). Stations and idle escort targets have `speed = accel = 0` and don't move.

`_apply_separation(delta)` runs once per frame after movement: O(N²) soft repulsion between live, undocked units. Per-class radii: small craft 18, capital wings/enemy capitals 32, transports/escort targets 28, carriers 60. The push is applied as a velocity nudge capped at `speed * 0.6 * delta * 4`, so it never dwarfs intended motion. Stationary units are skipped.

Friendly engagement uses `_engage_target(wing, target, delta)` — approach until within `1.1 × _best_cannon_range(wing)`, then `_orbit_target` at `0.85 × cannon_range`. Direction alternates by `wing_idx` parity so a flight doesn't stack on the same orbit angle. The combination of turn-rate-limited facing + per-arc weapon firing produces bursty cannon fire as the cone sweeps past the target.

`velocity`, `accel`, `turn_rate` are mission-only state (like ordnance counters). Not persisted in saves. `_launch_wing` zeroes `velocity` so a re-launched wing doesn't carry pre-dock momentum.

## Hazards

Each mission scatters 2–4 **nebulas** and 1–3 **asteroid fields** across the tactical arena (carrier corridor `x < 1300` is kept clear). Generated in `_spawn_hazards()`, stored in `_hazards: Array` as dicts (`{kind, center, radius, ...}`). Mission-only — not persisted.

- **Nebulas**: irregular gas-cloud blobs (union of overlapping circles). Sensor range is multiplied by `NEBULA_SENSOR_MULT = 0.5` for both teams when either the observer or target is inside one. `_in_nebula(pos)` is the lookup.
- **Asteroid fields**: circular regions of small dot blips. Capitals (player carrier, escort wings FRIGATE/DESTROYER/CRUISER, enemy frigate/destroyer/cruiser/carrier — checked by `_is_capital`) get a strong repulsion push in `_apply_separation` whenever they enter the field's radius (+`ASTEROID_PUSH_MARGIN`). Small craft fly through unimpeded.

Hazards are drawn early in `_draw_world` (after grid, before units) and shown faintly on the minimap.

## Fog of War (last-known)

- `_last_known: Dictionary` (enemy id → `{pos, facing, type}`) updated each frame when enemy is visible
- Dead enemies pruned from `_last_known`
- **Ghost blips**: enemies in `_last_known` but not currently visible are drawn in gray (45 % opacity) with a `?` marker at their last seen position
- **INTERCEPT/STRIKE**: only consider visible enemies for direct pursuit; fall back to last-known position; orbit on arrival if target not found
- Primary target is always in `_visible_enemy_ids` so it always has a current last-known entry

## Recon Wing

- `RECON` wing type: `detect_range = 680` (well above max enemy sensor range of 460)
- On SCOUT order: sweeps wide area; automatically retreats if any visible enemy closes within `SCOUT_SAFE_DIST = 520`
- Light armament (6 missiles + 14 ammo); not a front-line fighter

## Pause

- **Space** toggles pause (`_paused` bool in `TacticalView`)
- While paused: all simulation stops (movement, combat, timers, dock/repair)
- Camera pan and zoom remain active while paused
- A semi-transparent "— PAUSED —" overlay is drawn with "SPACE to resume" hint

## Tactical Map

- World size: `WORLD_W = 7000`, `WORLD_H = 5000`
- All spawn positions use these constants; no hardcoded coordinates
- Default camera zoom: 0.45 (reduced from 0.75 to accommodate the larger arena)

## Tactical HUD

Top bar is 44 px tall (two rows):
- Row 1: mission type | PRIMARY target name + hull bar
- Row 2: carrier HULL bar | FUEL bar | AMMO (munitions) bar — all sourced from `GameManager`
- RESUPPLY button spans both rows on the far right
- Wings panel starts at y=44 (directly below the top bar)

## Fog of War

Enemy units are hidden unless detected by a friendly unit within its `detect_range`.

- `_update_visibility()` runs every frame, populates `_visible_enemy_ids` dictionary
- Primary mission target is always revealed regardless of range
- Invisible enemies are excluded from: unit drawing, trails, minimap blips, right-click inspection
- Friendly `detect_range` values: wings = 500, carrier = 280, station/transport/escort = 0
- Detection radius drawn faintly around each friendly unit (8% opacity arc) as a visual aid
- Enemy `detect_range` is independent — it controls AI aggro range, not player visibility

## Mission Types

Generated by `MissionGenerator` from war state priority order:

1. `CARRIER_STRIKE` — enemy carrier within 3 hops
2. `DEFEND` (critical) — HQ-adjacent sector under heavy push
3. `STRIKE` — enemy cruiser within 4 hops
4. `SWEEP` — destroyer screen blocking advance
5. `ESCORT_RESUPPLY` — supply tier < 3, corridor contested
6. `INTERCEPT` — enemy frigates probing friendly border
7. `DEFEND` — any friendly sector losing ground
8. `RECON` — low-intel enemy sector
9. Fallback `RECON` — nearest non-friendly sector

## Save System

- Auto-save: `SaveManager.save_game()` called in `GameManager.return_to_base()`
- Auto-load: attempted in `BaseScreen._ready()` before `new_campaign()`
- Format: JSON, `SAVE_VERSION = 1`, path `user://save.json`
- Covers: all GameManager fields (including `deployed_wing_indices`, `reserve_wing_indices`), wings+pilots, all WarStateManager fields, full sector array
- **Not persisted**: per-mission `TUnit` ordnance (`missiles`, `ammo`, `torpedoes`) — runtime only, reset on each mission spawn

## Audio

`SoundManager` synthesises all sounds at runtime via `AudioStreamGenerator` (44100 Hz, 50 ms buffer). No audio files. Presets: `ui_click`, `wing_order`, `combat_hit`, `success`, `failure`, `wave_alarm`, `scan_complete`, `jump_tone`.

## GDScript Conventions (Godot 4.6)

- All `draw_*` calls are in `_draw()` / `_draw_world()` overrides; trigger with `queue_redraw()`
- Blip silhouettes follow the SVG geometry in `Frontier Carrier Command Sprites.html` (scale 0.5 — SVG units are 2× the in-game pixel size). Use `_svg_pt(sp, fwd, perp, scale, sx, sy)` in `TacticalView.gd` to map SVG points (nose-up convention, +x = right of nose) into rotated world space
- **No `sinf/cosf/absf/lerpf`** — use `sin/cos/abs/lerp`
- **`Dictionary.get()` returns `Variant`** — always annotate: `var x: int = dict.get("key", 0)`
- **Array index `[]` returns `Variant`** — cast or annotate explicitly
- **`abs(sin(...))` returns `Variant`** — wrap with `float(...)`
- **`draw_colored_polygon(pts, color)`** takes a single `Color`, not `PackedColorArray`
- **`Rect2` has no `.ZERO`** — use `Rect2()` instead
- `enum SectorControl` (not `Control`) to avoid shadowing Godot's built-in `Control` class
- `MissionData.MissionType` is the single source of truth for mission type enum
