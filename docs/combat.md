# Combat

Tactical-layer combat: enemy capital roster, hardpoint/firing-arc system, movement physics, hazards, and fog of war.

## Capital Ship Types (enemy)

All enemy capital silhouettes are asymmetric and nose-forward — the hull rotates to match `unit.facing` so heading reads at a glance. See `SPRITES.md` §3 for full geometry; in-engine draws live in `_blip_frigate / _blip_destroyer / _blip_cruiser / _blip_support_carrier / _blip_enemy_carrier` (TacticalView.gd) and take a `facing: float` parameter.

- **Frigate** — sleek dashed dart (~25×11 px), fast, fragile, stealth mode. Loadout mirrors the player FRIGATE (anti-fighter screen — fore/aft cannon + port AA sponson + omni AA missile rack); enemy is a tier weaker via lower `ENEMY_STATS` atk/def. Active abilities (Surge) are player-only.
- **Destroyer** — pointed gunship hull (~36×16 px), broad shoulders. Loadout mirrors the player DESTROYER (long-range torpedo platform — 2 medium cannons + 2 light AA cannons + 4 forward torpedo tubes). Active abilities (Long Lance Salvo) are player-only.
- **Cruiser** — long predatory fortress (~44×26 px) with pointed prow and sponson turrets, slow, heavy. Loadout mirrors the player CRUISER (heavy bombardment — 3 fore heavy cannons + 2 medium broadsides + 2 omni capital missile racks). Active abilities (Siege Mode) are player-only.
- **Support Carrier** — compact hangar boss (~28×18 px), mid-tier mini-carrier with two stern turrets and narrower hangar slit; sits between cruiser and full carrier in firepower and hull
- **Carrier** — asymmetric command boss (~40×28 px) with tapered prow and stern hangar slit, very slow, high hull

### Enemy Carrier-Launched Wings

Carrier-class enemies (carrier / support_carrier) ship into a mission with a fixed hangar of small craft. The roster mirrors the player's airframes — same `WING_STATS`, `WEAPONS_TABLE`, `WING_ORDNANCE` entries — but spawned with `team = 1`, `is_wing = true`, and `parent_id` set to the parent carrier. At spawn `_new_enemy_wing` knocks the airframe down by `ENEMY_WING_ATK_MUL = 0.85` (attack_power) and `ENEMY_WING_DEF_MUL = 0.95` (defense) so a player wing of equal craft count + a perked pilot consistently wins parity. Composition is anchored on a 2:1:1 ratio of fighters : heavy fighters : bombers:

| Parent class    | Bays | Composition (F / HF / B) |
|-----------------|------|--------------------------|
| Carrier         | 6    | 3 / 2 / 1                |
| Support Carrier | 4    | 2 / 1 / 1                |

Roster lives in `ENEMY_HANGAR_COMPOSITION` (TacticalView.gd). Wings are populated in `_spawn_enemy_hangar(parent)` whenever `_new_enemy()` mints a carrier-class hull.

**Launch cadence** — `_tick_enemy_hangar(parent, delta)` runs each frame from `_move_enemy`. Once any team-0 unit is within `ENEMY_LAUNCH_TRIGGER_RANGE = 1500 px` of the parent, the parent launches one ready wing every `ENEMY_LAUNCH_INTERVAL = 3.0 s`. Wings start docked with a small per-slot stagger so the first wave drips out instead of arriving in one burst.

**AI** — `_move_enemy_wing(wing, delta)` runs a small state machine on `ai_state`: `patrol` (loiter ~280 px around parent) → engage when a target lands inside `detect_range` → `rtb` when hull ≤ `ENEMY_WING_RTB_HULL = 0.30` or every weapon is dry → dock at parent for the same `REARM_TIME + REPAIR_TIME_SCALE * damage` interval as the player. Bombers (`unit_type = "BOMBER"`) prefer capital-class friendlies (player carrier, NPC capitals); fighters and heavy fighters prefer player wings, falling through to capitals.

**Parent death** — any wings still docked when their parent is destroyed burn with it (`_apply_damage` zeroes their hull and spawns explosions). Airborne wings with `parent_id == <dead carrier>` flip to feral: they keep fighting until killed but lose their RTB / refit option.

**Rendering** — enemy small craft fly the *same* silhouettes as player wings; `_draw_unit` routes any `team == 1 and is_wing` unit through `_blip_wing(sp, facing, unit.unit_type, C_ENEMY)`. No new blip functions, just the danger-red palette swap.

**Strategic feedback** — small-craft kills are mission-local: they do **not** appear in `_ENEMY_TYPE_TO_CLASS` and never decrement the sector's `enemy_fleet`. Only carrier-class kills feed the war state.

## Hardpoints / Firing Arcs

Combat is per-frame, projectile-aware. There is no `_resolve_combat()` 1Hz tick — `_update_weapons(delta)` ticks each hardpoint individually and `_advance_projectiles(delta)` flies missiles/torpedoes. The `COMBAT_INTERVAL` constant is gone.

Every spawned unit (wing, capital, station, enemy) gets its `weapons: Array` populated from `WEAPONS_TABLE` (`scripts/data/Weapons.gd` — single source of truth for hardpoints, variants, mods, perks, ordnance, and projectile motion). Each entry is a dict:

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
| Scout | twin nose cannons (fore narrow), nose missile |
| Fighter | 2× wing-root L-cannon + 2× inner M-cannon (all fore narrow) + belly missile |
| Heavy Fighter | 4× wing M-cannon + 2× nose H-cannon (`bias_capital 1.4`) + belly missile + **single torpedo** (`damage_mul 1.8`, `bias_capital 1.6`) + **twin rear turret** (180° rear) |
| Bomber | 4× wing M-cannon (mass-driver array) + **3× torpedo bay** (`damage_mul 1.8`, `bias_capital 1.6`) + rear turret (180° rear) + 2× side turrets (port + starboard broadside) — no missiles |
| Gunship | 4× omni M-cannon turrets + **2× omni missile racks** — pure all-arc projection, no fixed forward |
| Stealth Fighter | 2× nose L-cannon + nose missile + **single torpedo** (`damage_mul 1.8`, `bias_capital 1.6`) |
| Frigate (player + enemy) | fore cannon (30°), aft cannon (30°), port AA sponson (45° beam), **omni AA missile rack** — all `bias_fighter` ≥ 1.3, starboard hole intentional. Player exclusive: Surge ability |
| Destroyer (player + enemy) | fore + aft medium cannon (30°), port + starboard light AA cannon (45°, `bias_fighter 1.4`), **4× forward torpedo tube** (`damage_mul 1.6`, `bias_capital 1.6`, range 320) — long-range torpedo platform. Player exclusive: Long Lance Salvo ability |
| Cruiser (player + enemy) | 3× fore heavy turret (30°, `bias_capital 1.2–1.3`, range 220), port + starboard medium broadside (45°, range 175), 2× omni capital missile rack (`bias_capital 1.3`, range 260) — heavy bombardment platform. Player exclusive: Siege Mode ability |
| Enemy carrier | fore, aft, port, starboard (all 30° half) — large diagonal blind spots |
| Player carrier / station | 4× omni turrets |

**Cannon (hitscan):** resolves damage immediately when the target is in `arc + range`, spawns a fading tracer line in `_tracers`. **Missile (simulated):** spawns into `_projectiles`, homes at `MISSILE_TURN = 3.0 rad/s` toward the target id, ttl 1.8 s, hit radius 14 px. **Torpedo:** straight-line, slow (230 px/s), ttl 3.0 s, no homing. Heavy anti-capital damage — `damage_mul` 1.8 with `bias_capital` 1.6 on both HF and Bomber torpedoes. Hit radius scales with target size via `_torpedo_hit_radius` (carrier 48, cruiser 40, destroyer 32, frigate 26, station 42, escort target 30, small craft 14) — torpedoes hit reliably vs capitals but small craft can still dodge.

Friendly attackers can only target enemies in `_visible_enemy_ids` (fog of war respected); enemies always see friendlies. Carrier/station/transport/escort hardpoints have `ordnance: "none"` and never deplete carrier stores.

## Movement Physics

All units carry momentum. Each `TUnit` has `velocity: Vector2`, `accel: float` (units/s²), and `turn_rate: float` (rad/s). `_steer_toward(unit, dest, delta)` rotates `facing` toward the destination at most `turn_rate * delta`, ramps `velocity` toward `Vector2.RIGHT.rotated(facing) * speed` at `accel * delta`, then integrates `position`. There is no separate "set facing instantly" path — every facing change goes through `_rotate_toward` which respects the cap.

Per-class `accel` and `turn_rate` live in `WING_STATS` (`[speed, atk, def, range, accel, turn_rate]`) and `ENEMY_STATS` (`[speed, atk, def, range, detect, patrol_radius, accel, turn_rate]`). Wings turn fast (3–4 rad/s), capitals are sluggish (frigate 0.7, cruiser 0.35, carrier 0.15–0.18). Stations and idle escort targets have `speed = accel = 0` and don't move.

`_apply_hazard_pushback(delta)` runs once per frame after movement and applies asteroid-field repulsion to capitals. There is no unit-vs-unit soft separation — units may overlap freely. The push is applied as a velocity nudge capped at `speed * 0.6 * delta * 4`, so it never dwarfs intended motion.

Friendly engagement uses `_engage_target(wing, target, delta)` — approach until within `1.1 × _best_cannon_range(wing)`, then `_orbit_target` at `0.85 × cannon_range`. Direction alternates by `wing_idx` parity so a flight doesn't stack on the same orbit angle. The combination of turn-rate-limited facing + per-arc weapon firing produces bursty cannon fire as the cone sweeps past the target.

`velocity`, `accel`, `turn_rate` are mission-only state (like ordnance counters). Not persisted in saves. `_launch_wing` zeroes `velocity` so a re-launched wing doesn't carry pre-dock momentum.

## Hazards

Each mission scatters 2–4 **nebulas** and 1–3 **asteroid fields** across the tactical arena (carrier corridor `x < 1300` is kept clear). Generated in `_spawn_hazards()`, stored in `_hazards: Array` as dicts (`{kind, center, radius, ...}`). Mission-only — not persisted.

- **Nebulas**: irregular gas-cloud blobs (union of overlapping circles). Sensor range is multiplied by `NEBULA_SENSOR_MULT = 0.5` for both teams when either the observer or target is inside one. `_in_nebula(pos)` is the lookup.
- **Asteroid fields**: circular regions of small dot blips. Capitals (player carrier, escort wings FRIGATE/DESTROYER/CRUISER, enemy frigate/destroyer/cruiser/carrier — checked by `_is_capital`) get a strong repulsion push in `_apply_hazard_pushback` whenever they enter the field's radius (+`ASTEROID_PUSH_MARGIN`). Small craft fly through unimpeded.

Hazards are drawn early in `_draw_world` (after grid, before units) and shown faintly on the minimap.

## Fog of War

Enemy units are hidden unless detected by a friendly unit within its `detect_range`.

- `_update_visibility()` runs every frame, populates `_visible_enemy_ids` dictionary
- Primary mission target is always revealed regardless of range
- Invisible enemies are excluded from: unit drawing, trails, minimap blips, right-click inspection
- Friendly `detect_range` values: wings = 500, carrier = 280, station/transport/escort = 0
- Detection radius drawn faintly around each friendly unit (8% opacity arc) as a visual aid
- Enemy `detect_range` is independent — it controls AI aggro range, not player visibility

### Last-Known Tracking

- `_last_known: Dictionary` (enemy id → `{pos, facing, type}`) updated each frame when enemy is visible
- Dead enemies pruned from `_last_known`
- **Ghost blips**: enemies in `_last_known` but not currently visible are drawn in gray (45 % opacity) with a `?` marker at their last seen position
- **INTERCEPT/STRIKE**: only consider visible enemies for direct pursuit; fall back to last-known position; orbit on arrival if target not found
- Primary target is always in `_visible_enemy_ids` so it always has a current last-known entry
