# Combat

Tactical-layer mechanics: damage, hardpoints, slot classes, projectile motion, movement, fog of war, and hazards. Per-unit combat behaviour (enemy capitals, player-carrier auto behaviors, enemy carrier-launched wings) lives in `combat-units.md`. Ship hulls and per-airframe lore live in `wing-abilities.md`. Stat tables (speed / def / turn / detect) live in `wings-overview.md`.

`scripts/data/Weapons.gd` is the single source of truth for the numbers in this doc — when a number drifts, the code wins.

## Damage Formula

Every shot resolves in two phases: a **hit-chance gate** (defense as evasion) and a **damage roll** (purely attacker-side once a hit registers).

### Hit-chance phase

`defender.defense` is an **evasion stat (0–1)** — bigger silhouette → lower value, agile craft → higher value. It only governs whether a shot lands; it never reduces damage.

- **Cannons** (`CombatResolution.apply_cannon_damage`):

    ```
    hit_chance = clamp(CANNON_HIT_BASE + attacker.cannon_hit_bonus
                       - defender.defense * EVASION_SCALE,
                       CANNON_HIT_MIN, CANNON_HIT_MAX)
    ```

    `TacticalBalance.gd` defines `CANNON_HIT_BASE = 0.75`, `EVASION_SCALE = 0.6`, `CANNON_HIT_MIN = 0.10`, `CANNON_HIT_MAX = 0.99`. The VETERAN pilot perk adds `cannon_hit_bonus = 0.15` on top. A miss draws an overshoot tracer and stops; no damage roll happens.

- **Missiles / torpedoes** (`Projectiles.advance_projectiles`): a guided projectile reaches its target's hit radius (constant 14 px for missiles; size-scaled for torpedoes via `_torpedo_hit_radius`), then rolls evasion:

    ```
    if randf() < defender.defense * EVASION_SCALE: dodged   # projectile consumed, no damage
    else: impact → damage roll
    ```

    Cloaked targets break the lock entirely; the projectile flies straight and never reaches the impact check.

### Damage roll (`CombatResolution.roll_damage`)

Once a hit is confirmed, damage is purely attacker-side:

```
dmul = weapon.damage_mul
if attacker in Siege Mode: dmul *= CAP_SIEGE_DAMAGE_MUL    # 1.5
bias = weapon.bias_capital if target_is_capital else weapon.bias_fighter
att_roll = randf() * attacker.attack_power
                  * skill_mult(attacker)                    # pilot.skill_level / 3.0
                  * dmul * bias
damage   = att_roll * DAMAGE_SCALE                          # 0.10
```

`CombatResolution.skill_mult` returns 1.0 for any attacker without a player pilot — i.e. all enemy units, including launched wings. Player pilot skill 1–5 maps to 0.33×–1.67×, so player wings with veteran pilots out-damage parity-stat enemy wings even before `ENEMY_WING_ATK_MUL = 0.85` is applied.

After the roll, two perks adjust the final value in `CombatResolution.apply_damage`:

```
if attacker has HUNTER perk and target_is_capital: damage *= 1.30
if defender has VETERAN_CREW and not yet used:     damage = 0   (one-shot absorb)
```

ACE_PILOT crit applies to cannons only (`CombatResolution.apply_cannon_damage`) — missile/torpedo impacts do not roll the crit.

`bias_capital` and `bias_fighter` default to 1.0 — only weapons that explicitly favour a target class set them above 1.0. There is no defense subtraction in the damage path; toughness comes from `defender.hull`, not from attenuating each hit.

**DPS preservation across the squadron.** Small-craft wings spawn as `max_craft` (5) independent TUnits, so `attack_power` is computed per-craft as `WING_STATS[type][1] / max_craft`. A full-strength wing therefore lands the same total damage per second as the legacy single-blip implementation; losses thin DPS linearly (4 craft = 80% of stock, 3 craft = 60%). Each craft picks its own target every frame via `EnemyAI.pick_enemy_wing_target`, so the squadron splits fire across multiple enemies in arc — wing-level orders (STRIKE target, PATROL waypoint) propagate from the leader but do not force every craft to fire at the same enemy. Enemy carrier-launched wings mirror the model: per-craft `attack_power = WING_STATS[type][1] * ENEMY_WING_ATK_MUL / max_craft`, preserving both the 5-craft split and the 0.85 enemy parity penalty.

## Hardpoints / Firing Arcs

Combat is per-frame, projectile-aware. `CombatResolution.update_weapons(delta)` ticks each hardpoint independently and `Projectiles.advance_projectiles(delta)` flies missiles/torpedoes — there is no batched 1Hz combat tick.

Every spawned unit (wing, capital, station, enemy) populates its `weapons: Array` from `WEAPONS_TABLE` (`Weapons.gd`). Each entry is a dict:

```
{
    kind: "cannon" | "missile" | "torpedo",
    ordnance: "ammo" | "missile" | "torpedo" | "none",   # "none" = capital, never depletes carrier stores
    arc_center: float,      # rad offset from facing (0 = fore, ±PI/2 = beam, PI = aft)
    arc_half: float,        # half-angle (radians); >= PI is treated as omni
    range: float,
    cd_max: float, cd: float,
    damage_mul: float,
    bias_capital: float,    # default 1.0
    bias_fighter: float,    # default 1.0
    hp_x, hp_y: float,      # SVG-space mount point (muzzle / projectile origin)
}
```

**Standard arc constants** (`Weapons.gd`, half-angles in radians):

| Constant | Half | Total cone | Used by |
|---|---|---|---|
| `ARC_NARROW`  | 12.5° | 25°  | small-craft forward cannons |
| `ARC_MISSILE` | 17.5° | 35°  | missile launchers |
| `ARC_QUARTER` | 30°   | 60°  | capital fore/aft, torpedo tubes |
| `ARC_BROAD`   | 45°   | 90°  | capital broadside |
| `ARC_REAR`    | 90°   | 180° | wing rear turret (centred on `PI`) |
| `ARC_OMNI`    | ≥π    | full | turrets with no blind spot |

**Per-airframe hardpoint summary** — slot count, arc, class. Damage / range / cooldown numbers are in `WEAPONS_TABLE`; only the *shape* of each airframe lives here.

| Unit | Hardpoints (count × class @ arc) |
|---|---|
| Scout | 2× L_CANNON @ ARC_NARROW (fore) + 1× MISSILE @ ARC_MISSILE (fore) |
| Fighter | 2× L_CANNON + 2× M_CANNON @ ARC_NARROW (fore) + 1× MISSILE @ ARC_MISSILE (belly) |
| Heavy Fighter | 4× M_CANNON + 2× H_CANNON (`bias_capital 1.4`) @ ARC_NARROW (fore) + 1× MISSILE (belly) + 1× TORPEDO (`damage_mul 1.8`, `bias_capital 1.6`, fore) + 2× L_CANNON @ ARC_REAR |
| Bomber | 4× M_CANNON @ ARC_NARROW (fore mass-driver array) + 3× TORPEDO (`damage_mul 1.8`, `bias_capital 1.6`, fore) + 1× L_CANNON @ ARC_REAR + 2× L_CANNON @ ARC_BROAD (port + starboard). **No missile rack** — Bomber is cannon + torpedo only |
| Gunship | 4× M_CANNON @ ARC_OMNI + 2× MISSILE @ ARC_OMNI |
| Stealth Fighter | 2× L_CANNON + 1× MISSILE @ ARC_NARROW/MISSILE (fore) + 1× TORPEDO (`damage_mul 1.8`, `bias_capital 1.6`, fore) |
| Frigate | 1× CAP_CANNON_LIGHT @ ARC_QUARTER (fore) + 1× @ ARC_QUARTER (aft) + 1× @ ARC_BROAD (port AA sponson) + 1× CAP_MISSILE @ ARC_OMNI. All cannons `bias_fighter ≥ 1.3`. **Starboard intentionally blind** — flank from the right to neutralise the AA arc |
| Destroyer | 2× CAP_CANNON_MEDIUM @ ARC_QUARTER (fore + aft) + 2× CAP_CANNON_LIGHT @ ARC_BROAD (port + stbd, `bias_fighter 1.4`) + 4× CAP_TORPEDO_LR @ ARC_QUARTER (fore-mounted, `damage_mul 1.6`, `bias_capital 1.6`) — long-range torpedo platform |
| Cruiser | 3× CAP_CANNON_HEAVY @ ARC_QUARTER (port shoulder + stbd shoulder + centerline prow, `bias_capital 1.2–1.3`) + 2× CAP_CANNON_MEDIUM @ ARC_BROAD (broadsides) + 2× CAP_MISSILE @ ARC_OMNI (`bias_capital 1.3`) |
| Enemy carrier | 4× cannon @ ARC_QUARTER (fore + aft + port + stbd) — large diagonal blind spots between arcs |
| Support carrier | 2× cannon @ ARC_QUARTER (fore + aft) + 2× cannon @ ARC_BROAD (broadsides) — lighter than fleet carrier |
| Player carrier | 4× cannon @ ARC_QUARTER (fore + aft + port + stbd) |
| Defense station | 4× cannon @ ARC_OMNI (fortified point-defense) |

**Targeting & visibility** — friendly attackers can only fire on enemies in `_visible_enemy_ids` (fog of war respected). Enemies always see friendlies. Cloaked Stealth Fighters are skipped by enemy target acquisition during `cloak_until` (see `wing-abilities.md`).

## Slot Classes & Variants

`WING_SLOT_CLASS` (`Weapons.gd`) declares which class each hardpoint accepts, in the same order as `WEAPONS_TABLE`. Each class has 1 stock variant (cost 0, all multipliers 1.0) plus 2 paid variants in `WEAPON_VARIANTS`. Variants overlay multiplicative tweaks: `range_mul`, `cd_mul`, `damage_mul`, optional `bias_capital_mul` / `bias_fighter_mul`. Stock variants are free; non-stock variants unlock once globally per `(slot_class, variant_id)` into `GameManager.owned_variants`, then equip freely.

Variants are applied at spawn in `UnitFactory.apply_weapon_variants` (player wings only — enemies always fly stock). The same function stamps `variant_id` and `slot_class` onto each hardpoint dict so the render layer can give each variant a distinct in-flight tell (warm/long/rapid roles, cannon class width). See `TacticalStyle.gd` for the visual mapping and `rendering.md` § Weapon FX for examples.

| Class | Used by | Tier role |
|---|---|---|
| `L_CANNON`           | Scout, Fighter, Stealth Fighter, HF rear, Bomber rear/broadside | small-craft light, high-RPM |
| `M_CANNON`           | Fighter inner pair, HF wing battery, Bomber mass-driver array, Gunship corner turrets | small-craft medium, balanced |
| `H_CANNON`           | Heavy Fighter nose pair (anti-capital) | small-craft heavy |
| `MISSILE`            | All small-craft missile racks | self-defense + opportunity strike |
| `TORPEDO`            | HF, Bomber, Stealth Fighter | anti-capital killshot |
| `CAP_CANNON_LIGHT`   | Frigate (all 3 cannons), Destroyer broadsides | capital AA |
| `CAP_CANNON_MEDIUM`  | Destroyer fore/aft, Cruiser broadsides | capital main battery |
| `CAP_CANNON_HEAVY`   | Cruiser fore turrets | capital siege battery |
| `CAP_MISSILE`        | Frigate omni rack, Cruiser racks | capital missile |
| `CAP_TORPEDO_LR`     | Destroyer (4× forward) | long-range capital torpedo |

See `Weapons.WEAPON_VARIANTS` for the catalog. The armory UI in `LoadoutScreen` shows per-variant range/cd/damage strips; cost lines come from this dict.

## Projectile Motion

| | speed (px/s) | TTL (s) | Hit radius (px) | Homing |
|---|---|---|---|---|
| Cannon (hitscan) | — | tracer life `0.10` | — | — |
| Missile          | `380` | `5.4`  | `14` | yes — `MISSILE_TURN = 3.0 rad/s` |
| Torpedo          | `230` | `12.0` | scaled by target size (see below) | yes — `TORPEDO_TURN = 0.7 rad/s` × variant `torpedo_turn_mul` |

All guided projectiles spawn with **lead aim** (`Projectiles.lead_intercept`) — the launch vector is solved for the predicted impact point given the target's current velocity, so a torpedo on a slow capital lands without needing the in-flight homing budget. Homing then corrects from there: missiles snap to deflection shots (3.0 rad/s), torpedoes drift toward the lead point (0.7 rad/s base) and converge on anything they were close to anyway. Cloaked targets break the lock; the projectile keeps its last vector.

If the attacker dies mid-flight, projectile impact rolls through `Projectiles.roll_damage_synthetic` at `attack_power = 1.0` and skips both `skill_mult` and Siege Mode multipliers. Niche corner — a salvo whose launcher dies still lands measurable damage.

**Torpedo variant turn-rate trade.** Each torpedo variant (small-craft `TORPEDO`, capital `CAP_TORPEDO_LR`) declares a `torpedo_turn_mul` overlay on `TORPEDO_TURN`:
- **Heavy / sluggish** (`PLASMA_TORP` 0.5×, `CAP_TORP_LR` 0.4×) — high yield, lazy tracker. Lands consistently on slow / large capitals (cruiser, carrier) where lead aim already nails the shot.
- **Stock** (`HEAVY_TORP`, `CAP_TORP`) — 1.0× balanced.
- **Agile** (`RAPID_TORP` 2.2×, `CAP_PLASMA_T` 2.2×) — lighter warhead, tight homing. Chases small fast capitals (frigate, destroyer) that veer wide of a stock shot.

**Torpedo hit radius** scales with target size via `_torpedo_hit_radius`: carrier 48, cruiser 40, support carrier 38, destroyer 32, frigate 26, station 42, escort target 30, small craft 14. Torpedoes hit reliably vs capitals; small craft can still dodge.

**Impact explosions.** Confirmed missile / torpedo impacts spawn a small impact-tier burst at the impact point — distinct from unit-death explosions. Fires regardless of damage (VETERAN_CREW absorb still shows the burst; the impact happened, the damage didn't). Dodged projectiles (evasion roll succeeds) are consumed silently. See `rendering.md` § Projectile Impact Explosions for the visual tiers.

All constants live at the top of `Weapons.gd`.

## Movement Physics

All units carry momentum. Each `TUnit` has `velocity: Vector2`, `accel: float` (units/s²), and `turn_rate: float` (rad/s). `WingCombat.steer_toward(unit, dest, delta)` rotates `facing` toward the destination at most `turn_rate * delta`, ramps `velocity` toward `Vector2.RIGHT.rotated(facing) * speed` at `accel * delta`, then integrates `position`. Every facing change goes through `WingCombat.rotate_toward` — there is no instant-snap path.

Per-class `accel` and `turn_rate` are read from `WING_STATS` and `ENEMY_STATS` (`scripts/sim/UnitFactory.gd`; the view aliases both names). Wings turn fast (2.0–4.2 rad/s; Bomber slowest, Stealth Fighter fastest); capitals are sluggish (Frigate 0.90, Destroyer 0.55, Cruiser 0.35; enemy carrier 0.15). Stations and idle escort targets have `speed = accel = 0` and don't move.

`_apply_hazard_pushback(delta)` runs once per frame after movement and applies asteroid-field repulsion to capitals (small craft fly through unimpeded). Push is capped at `speed * 2.4 * delta` so it never dwarfs intended motion.

There is **no unit-vs-unit separation** — units may overlap freely. Why: the radar-blip aesthetic doesn't need physical collision, and overlap-allowed simplifies orbit/escort geometry. If separation is ever added, expect orbit/strike paths to need re-tuning.

**Engagement geometry** — `WingCombat.engage_target(wing, target, delta)` dispatches on `ENGAGE_PROFILE[wing.unit_type]`. Per-airframe agents register a profile dict with a `kind` field; absent entries fall through to `pursuit`.

- **`pursuit`** (default, `WingCombat.engage_pursuit`) — a three-line fly-through: steer at `WingCombat.pursuit_aim_point(wing, target, side)` every tick, where `side` alternates by `wing_idx` parity so a flight doesn't stack on the same arc. The aim point is the target's linearly-predicted position (`lead_t = clampf(d / 600, 0, 0.4)`) plus a perpendicular offset of `clampf(70 - d × 0.35, 14, 55)` px — tight at long range for maximum time-on-target through the fore cone, wider close in so the attacker breaks past instead of ramming. There is **no ring to hold and no range term**: pursuit never consults weapon range, so it is the attack geometry for dogfighters and AA screens that simply want the target inside their forward cannon cone.
- **`kite`** (`WingCombat.engage_kite`) — orbit at the profile's `kite_range`; if the target closes inside `break_dist`, break perpendicular to the engagement vector to re-establish range; close back in when range exceeds `kite_range × 1.1`. Used by strike-class wings (Bomber, Heavy Fighter, Stealth Fighter, capital long-lance platforms) that want to fight at torpedo range without diving inside enemy gun range.

Standoff distance is therefore a `kite`-only dial (`kite_range` / `break_dist` per profile in `ENGAGE_PROFILE`) — tuning how close a pursuing wing comes means editing `WingCombat.pursuit_aim_point`'s offset curve, not a range multiplier. Turn-rate-limited facing + per-arc weapon firing produces bursty cannon fire as the cone sweeps past the target.

`velocity`, `accel`, `turn_rate` are mission-only state — not persisted in saves. `_launch_wing` zeroes `velocity` so a relaunched wing doesn't carry pre-dock momentum.

## Determinism (lockstep)

Combat resolution has **no unseeded randomness**. Every roll that used to call
global `randf()` — the cannon hit gate, the damage roll, ACE crit, missile /
torpedo evasion, PD-curtain intercept — now draws from `SimRandom`
(`scripts/net/SimRandom.gd`), a pure function of an integer key built only from
already-synchronized state: the sim tick, unit ids, the hardpoint index, the
projectile id. Same key → same value on every client, every run.

Rolls that would otherwise share a key tuple (the hit gate and the damage roll
on the same shot) are separated by per-purpose salts (`_SALT_CANNON_HIT`,
`_SALT_CANNON_DMG`, `_SALT_ACE_CRIT`, …) so they draw from independent streams
instead of correlating.

**The hit/miss gate stayed binary** rather than folding evasion into a damage
multiplier (the plan's alternative). The miss is a visible tell — it draws an
overshoot tracer — and damage-scaling would have deleted that feedback.

`tests/unit/TestDeterminism.gd` is the regression guard; see
`specs/multiplayer-plan.md` §3 for the full rules on what may and may not keep a
local RNG (short version: cosmetic-only values that never feed a sim read).

## Fog of War

Enemy units are hidden unless detected by a friendly unit within its `detect_range`.

- `Fog.update_visibility()` runs every frame and populates **two per-side sets** in one pass: `_visible_enemy_ids` ("what team 0 sees of team 1") and `_visible_friendly_ids` (the mirror). They are indexed by *side*, not by client, and are identical on every peer — which is what makes it safe for the sim (targeting) and not just the view to read them. Rendering goes through `_vis_set_for(_local_team)` / `_fog_hidden(u)`, because a client on team 1 sees through the mirrored set. Co-op shared vision is free: every friendly sensor feeds the same per-side set.
- Invisible enemies are excluded from: unit drawing, trails, minimap blips, right-click inspection, and friendly target acquisition.
- Friendly `detect_range`: wings 500–1000 (Scout 1000, Stealth Fighter 800, others 500), carrier 280, escort target / transport 200, station 0.
- Enemy `detect_range` controls AI aggro range, not player visibility — read from `ENEMY_STATS[6]`.
- Detection radius is drawn faintly around each friendly unit (8% opacity arc) as a visual aid.

**Primary mission target is NOT auto-revealed.** Players must scout to it like any other enemy. Why: removes a free-information shortcut and rewards Scout/Stealth Fighter use.

**Nebulas** multiply observer detect_range by `NEBULA_SENSOR_MULT = 0.5` when either the observer or the target is inside one. The multiplier applies once and does not stack if both are in (separate) nebulas — flat 0.5×, easier for the player to model.

### Last-Known Tracking

- `_last_known: Dictionary` (enemy id → `{pos, facing, type}`) updates every frame the enemy is visible.
- When an enemy dies, its last-known entry is **retained for ~1.0 s** so the player sees the kill register, then pruned.
- **Ghost blips** — enemies in `_last_known` but not currently visible draw in gray (45% opacity) with a `?` marker at last seen position.
- **INTERCEPT / STRIKE** orders only consider visible enemies for direct pursuit; if the target slips back into fog, the wing navigates to its last-known position and orbits when it arrives.

## Hazards

Each mission scatters 2–4 **nebulas** and 1–3 **asteroid fields** across the tactical arena. Spawn corridors at both ends (player side `x < 3680`, enemy side mirrored at `x > WORLD_W - 3680`) are kept clear so neither carrier deploys inside a hazard. Generated in `_spawn_hazards()`, stored in `_hazards: Array` as dicts (`{kind, center, radius, ...}`). Mission-only — not persisted.

- **Nebulas** — irregular gas-cloud blobs (union of overlapping circles). Affect detection per the Fog of War section above. `_in_nebula(pos)` is the lookup.
- **Asteroid fields** — circular regions of small dot blips. Capitals (player carrier, escort wings FRIGATE/DESTROYER/CRUISER, enemy frigate/destroyer/cruiser/carrier — checked by `_is_capital`) get a strong repulsion push in `_apply_hazard_pushback` whenever they enter the field's radius (+`ASTEROID_PUSH_MARGIN`). Small craft are unimpeded. **Siege Mode cannot be activated while the cruiser is inside an asteroid field** — `_try_fire_siege_mode` rejects the activation (prints `SIEGE BLOCKED — CLEAR ASTEROID FIELD`, no charge spent). Stage clear of fields before pressing [Y].

Hazards draw early in `_draw_world` (after grid, before units) and show faintly on the minimap.
