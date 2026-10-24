# Combat

Tactical-layer mechanics: damage, hardpoints, slot classes, projectile motion, movement, fog of war, hazards, and the enemy roster's combat-relevant deltas. Ship hulls and per-airframe lore live in `wing-abilities.md`. Stat tables (speed / def / turn / detect) live in `wings-overview.md`.

`scripts/data/Weapons.gd` is the single source of truth for the numbers in this doc — when a number drifts, the code wins.

## Damage Formula

Every shot resolves in two phases: a **hit-chance gate** (defense as evasion) and a **damage roll** (purely attacker-side once a hit registers).

### Hit-chance phase

`defender.defense` is an **evasion stat (0–1)** — bigger silhouette → lower value, agile craft → higher value. It only governs whether a shot lands; it never reduces damage.

- **Cannons** (`_apply_cannon_damage`):

    ```
    hit_chance = clamp(CANNON_HIT_BASE + attacker.cannon_hit_bonus
                       - defender.defense * EVASION_SCALE,
                       CANNON_HIT_MIN, CANNON_HIT_MAX)
    ```

    Constants in `TacticalView.gd`: `CANNON_HIT_BASE = 0.75`, `EVASION_SCALE = 0.6`, `CANNON_HIT_MIN = 0.10`, `CANNON_HIT_MAX = 0.99`. The VETERAN pilot perk adds `cannon_hit_bonus = 0.15` on top. A miss draws an overshoot tracer and stops; no damage roll happens.

- **Missiles / torpedoes** (`_advance_projectiles`): a guided projectile reaches its target's hit radius (constant 14 px for missiles; size-scaled for torpedoes via `_torpedo_hit_radius`), then rolls evasion:

    ```
    if randf() < defender.defense * EVASION_SCALE: dodged   # projectile consumed, no damage
    else: impact → damage roll
    ```

    Cloaked targets break the lock entirely; the projectile flies straight and never reaches the impact check.

### Damage roll (`_roll_damage`)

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

`_skill_mult` returns 1.0 for any attacker without a player pilot — i.e. all enemy units, including launched wings. Player pilot skill 1–5 maps to 0.33×–1.67×, so player wings with veteran pilots out-damage parity-stat enemy wings even before `ENEMY_WING_ATK_MUL = 0.85` is applied.

After the roll, two perks adjust the final value in `_apply_damage`:

```
if attacker has HUNTER perk and target_is_capital: damage *= 1.30
if defender has VETERAN_CREW and not yet used:     damage = 0   (one-shot absorb)
```

ACE_PILOT crit applies to cannons only (`_apply_cannon_damage`) — missile/torpedo impacts do not roll the crit.

`bias_capital` and `bias_fighter` default to 1.0 — only weapons that explicitly favour a target class set them above 1.0. There is no defense subtraction in the damage path; toughness comes from `defender.hull`, not from attenuating each hit.

**DPS preservation across the squadron.** Small-craft wings spawn as `max_craft` (5) independent TUnits, so `attack_power` is computed per-craft as `WING_STATS[type][1] / max_craft`. A full-strength wing therefore lands the same total damage per second as the legacy single-blip implementation; losses thin DPS linearly (4 craft = 80% of stock, 3 craft = 60%). Each craft picks its own target every frame via `_pick_enemy_wing_target`, so the squadron splits fire across multiple enemies in arc — wing-level orders (STRIKE target, PATROL waypoint) propagate from the leader but do not force every craft to fire at the same enemy. Enemy carrier-launched wings mirror the model: per-craft `attack_power = WING_STATS[type][1] * ENEMY_WING_ATK_MUL / max_craft`, preserving both the 5-craft split and the 0.85 enemy parity penalty.

## Hardpoints / Firing Arcs

Combat is per-frame, projectile-aware. `_update_weapons(delta)` ticks each hardpoint independently and `_advance_projectiles(delta)` flies missiles/torpedoes — there is no batched 1Hz combat tick.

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

Variants are applied at spawn in `_apply_weapon_variants` (player wings only — enemies always fly stock). The same function stamps `variant_id` and `slot_class` onto each hardpoint dict so the render layer can give each variant a distinct in-flight tell (warm/long/rapid roles, cannon class width). Visual mapping lives entirely in `TacticalView.gd` — see `rendering.md` § Weapon FX.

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

All guided projectiles spawn with **lead aim** (`_lead_intercept`) — the launch vector is solved for the predicted impact point given the target's current velocity, so a torpedo on a slow capital lands without needing the in-flight homing budget. Homing then corrects from there: missiles snap to deflection shots (3.0 rad/s), torpedoes drift toward the lead point (0.7 rad/s base) and converge on anything they were close to anyway. Cloaked targets break the lock; the projectile keeps its last vector.

If the attacker dies mid-flight, projectile impact rolls through `_roll_damage_synthetic` at `attack_power = 1.0` and skips both `skill_mult` and Siege Mode multipliers. Niche corner — a salvo whose launcher dies still lands measurable damage.

**Torpedo variant turn-rate trade.** Each torpedo variant (small-craft `TORPEDO`, capital `CAP_TORPEDO_LR`) declares a `torpedo_turn_mul` overlay on `TORPEDO_TURN`:
- **Heavy / sluggish** (`PLASMA_TORP` 0.5×, `CAP_TORP_LR` 0.4×) — high yield, lazy tracker. Lands consistently on slow / large capitals (cruiser, carrier) where lead aim already nails the shot.
- **Stock** (`HEAVY_TORP`, `CAP_TORP`) — 1.0× balanced.
- **Agile** (`RAPID_TORP` 2.2×, `CAP_PLASMA_T` 2.2×) — lighter warhead, tight homing. Chases small fast capitals (frigate, destroyer) that veer wide of a stock shot.

**Torpedo hit radius** scales with target size via `_torpedo_hit_radius`: carrier 48, cruiser 40, support carrier 38, destroyer 32, frigate 26, station 42, escort target 30, small craft 14. Torpedoes hit reliably vs capitals; small craft can still dodge.

**Impact explosions.** Confirmed missile / torpedo impacts spawn a small impact-tier burst at the impact point — distinct from unit-death explosions. Fires regardless of damage (VETERAN_CREW absorb still shows the burst; the impact happened, the damage didn't). Dodged projectiles (evasion roll succeeds) are consumed silently. See `rendering.md` § Projectile Impact Explosions for the visual tiers.

All constants live at the top of `Weapons.gd`.

## Movement Physics

All units carry momentum. Each `TUnit` has `velocity: Vector2`, `accel: float` (units/s²), and `turn_rate: float` (rad/s). `_steer_toward(unit, dest, delta)` rotates `facing` toward the destination at most `turn_rate * delta`, ramps `velocity` toward `Vector2.RIGHT.rotated(facing) * speed` at `accel * delta`, then integrates `position`. Every facing change goes through `_rotate_toward` — there is no instant-snap path.

Per-class `accel` and `turn_rate` are read from `WING_STATS` and `ENEMY_STATS` (`TacticalView.gd`). Wings turn fast (2.0–4.2 rad/s; Bomber slowest, Stealth Fighter fastest); capitals are sluggish (Frigate 0.90, Destroyer 0.55, Cruiser 0.35; enemy carrier 0.15). Stations and idle escort targets have `speed = accel = 0` and don't move.

`_apply_hazard_pushback(delta)` runs once per frame after movement and applies asteroid-field repulsion to capitals (small craft fly through unimpeded). Push is capped at `speed * 2.4 * delta` so it never dwarfs intended motion.

There is **no unit-vs-unit separation** — units may overlap freely. Why: the radar-blip aesthetic doesn't need physical collision, and overlap-allowed simplifies orbit/escort geometry. If separation is ever added, expect orbit/strike paths to need re-tuning.

**Engagement geometry** — `_engage_target(wing, target, delta)` dispatches on `ENGAGE_PROFILE[wing.unit_type]`. Per-airframe agents register a profile dict with a `kind` field; absent entries fall through to `pursuit`.

- **`pursuit`** (default, `_engage_pursuit`) — close to within `1.1 × max_engage_range`, then `_orbit_target` at `0.85 × max_engage_range`. Orbit direction alternates by `wing_idx` parity so a flight doesn't stack on the same arc. Used by dogfighters and AA screens that want to keep the target inside their forward cannon cone.
- **`kite`** (`_engage_kite`) — orbit at the profile's `kite_range`; if the target closes inside `break_dist`, break perpendicular to the engagement vector to re-establish range; close back in when range exceeds `kite_range × 1.1`. Used by strike-class wings (Bomber, Heavy Fighter, Stealth Fighter, capital long-lance platforms) that want to fight at torpedo range without diving inside enemy gun range.

`max_engage_range` (used by `pursuit`) is the longest weapon range on the wing — for strike wings that's the torpedo range; for cannon-only wings it's the longest cannon. Turn-rate-limited facing + per-arc weapon firing produces bursty cannon fire as the cone sweeps past the target.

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

- `_update_visibility()` runs every frame and populates **two per-side sets** in one pass: `_visible_enemy_ids` ("what team 0 sees of team 1") and `_visible_friendly_ids` (the mirror). They are indexed by *side*, not by client, and are identical on every peer — which is what makes it safe for the sim (targeting) and not just the view to read them. Rendering goes through `_vis_set_for(_local_team)` / `_fog_hidden(u)`, because a client on team 1 sees through the mirrored set. Co-op shared vision is free: every friendly sensor feeds the same per-side set.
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

## Enemy Roster

Hull silhouettes and lineage live in `wing-abilities.md` (one description per ship class; enemies fly the same hulls as the matching player capital). This section only covers what is *different* about enemy units in combat.

### Team model (single-player and multiplayer)

`TUnit.team` is the **hostility axis** and stays binary: 0 and 1 are the two
sides, and `a.team != b.team` is the whole hostility rule. Every multiplayer
mode is two-sided (1v1 / 2v2 / 4v4 are two human teams of 1 / 2 / 4; co-op is
humans on team 0 against an AI on team 1), so this is sufficient — players
*within* a side are separated by `TUnit.owner_peer_id`.

Two fields carry what `team` used to imply:

- **`owner_peer_id`** — command authority. `_apply_command` rejects a networked
  command whose issuing peer doesn't own the target unit.
- **`ai_controlled`** — who drives movement each tick. In single-player this is
  exactly the team 0 / team 1 split; in PvP a *human* carrier sits on team 1 and
  must still run the player order state machine, so the `_move_friendly` /
  `_move_enemy` dispatch keys off control, not side. The per-tick side ordering
  (team 0 then team 1) is unchanged — it is observable, so it must not drift.

**Friendly fire is off.** `_find_target_for_weapon` resolves `target_team` as
the attacker's opposite side, so a unit can never acquire anything on its own
side. This is existing behaviour, not an added rule, in both co-op and PvP.

**Carriers.** `_carrier_ids` maps peer → carrier unit id; `_carrier_id` remains
the *local* player's. `_carrier_for(u)` resolves a unit's own carrier for
escort, RTB, docking and hangar anchoring — without it a teammate's bomber would
escort and land on your deck. RTB rearm debits the **owner's** stores
(`GameManager.consume_resources_for`).

### Enemy Capitals

Loadouts mirror the matching player capital (see `WEAPONS_TABLE` lowercase keys `frigate / destroyer / cruiser / carrier / support_carrier`). Player-exclusive active abilities — Surge / Long Lance Salvo / Siege Mode — are not available to enemies.

Stats are at parity with the player's same-class capital (no atk/def scale-down). Asymmetry comes from later mechanics (captain perks, escort composition), not from baseline stat tiers.

**Frigate — Phantom Veil** (passive, hull-triggered, once per life). The first time an enemy frigate's hull crosses below `PHANTOM_VEIL_THRESHOLD = 0.40`, it cloaks for `PHANTOM_VEIL_DURATION = 5.0 s` and gains `PHANTOM_VEIL_SPEED_MUL = 1.4` for the duration. Reuses the existing cloak machinery (`cloak_until` / `cloak_decloak_until` / `speed_mul`), so every cloak gate already in the codebase lights up uniformly: fog of war drops the frigate from `_visible_enemy_ids`, friendly target acquisition (incl. NPC capital allies who normally bypass fog) skips it, in-flight missiles drop their lock and lose their proximity hit. Firing exposes the frigate for `CLOAK_DECLOAK_DURATION = 1.0 s` (decloak-on-fire stamp), then it re-cloaks for the rest of the duration. One use per life — `phantom_veil_used` latches `true` at first trigger; the frigate cannot veil again. Strategic implication: a frigate dropping below 40% hull becomes a momentary ghost — focus-fire to finish it before the threshold or expect a fast counter-punch from a flank as it breaks contact and reorients.

**Fleet Carrier — Standoff Drift** (passive, threat-reactive). The Fleet Carrier (`unit_type == "carrier"`, the briefing's named target) moves now — `ENEMY_STATS["carrier"]` is `speed = 14, accel = 8`. While any team-0 unit sits inside `CARRIER_DRIFT_TRIGGER_RANGE = 1900 px`, `_carrier_standoff_drift` orients fore toward the hull-weighted centroid of the player cluster and reverses thrust directly away from it (full speed inside `CARRIER_DRIFT_MIN_DIST = 1500 px`, half speed outside). Keeps the strongest forward gun arc on the threat axis and rotates the diagonal blind spots off it, so a wing that wants to flank has to chase the centroid and circle around. Out of trigger range the carrier falls back to the standard `_capital_ai_step` patrol. The Support Carrier (`unit_type == "support_carrier"`) does **not** drift — it stays a 17.6 px/s harasser on its existing patrol. Drift state is mission-only; not persisted.

**Fleet Carrier — Alpha Strike Launch** (passive, one-shot). The first time `_tick_enemy_hangar` trips its launch trigger on a Fleet Carrier, every ready wing in the hangar is launched in the same frame and `_launch_enemy_alpha_strike` stamps a shared anchor (player carrier preferred; closest team-0 unit if the carrier is gone) onto every Bomber and Heavy Fighter craft (`strike_target_id` and `target_id` both set so the override skips the standard detect-range gate in `_pick_enemy_wing_target`). Fighters launch alongside but keep flexible target picks (escort role). After the alpha, `parent.first_wave_fired` latches and subsequent launches drip out at `ENEMY_LAUNCH_INTERVAL = 3.0 s`. Gated to `unit_type == "carrier"` only — Support Carriers can't credibly alpha-strike with a 2F/1HF hangar and stay on the trickle. Latch is mission-only; not persisted.

### Player Carrier (Auto Behaviors)

The player carrier moves only on player waypoints, but two passive auto-behaviors fire from `_move_carrier` every frame. Both are mission-only and class-agnostic (Escort / Fleet / Supercarrier all share the same triggers).

**Auto-Broadside posture** (`_try_carrier_broadside`). When the carrier has no waypoint and `_carrier_broadside_threat` finds a heavy enemy capital inside `BROADSIDE_TRIGGER_RANGE = 720 px` (visible via fog), the carrier rotates to put the threat on the *closer* beam — port (`-π/2`) or starboard (`+π/2`) — and stamps `broadside_until = _mission_time + BROADSIDE_RENEW_TTL (0.5 s)`, renewed each tick the threat persists. While `broadside_until > _mission_time` and the firing weapon is a beam slot (`_is_broadside_slot`, `arc_center` within ~3° of ±π/2), the cannon's range is multiplied by `BROADSIDE_RANGE_MUL = 1.2`, cooldown by `BROADSIDE_CD_MUL = 0.7`, damage by `BROADSIDE_DAMAGE_MUL = 1.3`. Issuing a new waypoint, the threat dying, leaving arc, or going out of range cancels the posture (the renewal lapses). Threat priority weights heaviest-first (carrier > support_carrier > cruiser > destroyer > frigate), tied closest-first. Fore/aft slots are not buffed — only the two beam slots.

**Auto-PD-Curtain** (`_try_carrier_pd_curtain`). One charge per mission (`pd_bubble_charges = 1` set in `_spawn_carrier`). Each frame `_move_carrier` scans `_projectiles` for enemy missiles and torpedoes targeting the carrier within `PD_BUBBLE_TRIGGER_RANGE = 800 px`. If the count of inbound missiles ≥ `PD_BUBBLE_TRIGGER_MISSILES (4)` or torpedoes ≥ `PD_BUBBLE_TRIGGER_TORPS (1)`, a charge is consumed and `pd_bubble_until = _mission_time + PD_BUBBLE_DURATION (5 s)` is stamped. While the bubble is up, `_advance_projectiles` evaluates every enemy missile/torpedo at the top of its tick: if the projectile sits inside `PD_BUBBLE_RADIUS = 600 px` of the carrier, it rolls `PD_BUBBLE_INTERCEPT_PCT = 0.6` to be neutralised that tick. Per-tick rolls compound — at 60 fps a projectile lingering inside the bubble has effectively no chance of completing its run. Notification chip reads `PD CURTAIN ENGAGED` on activation. Charge does not persist across save/load (mission-only).

### Enemy Carrier-Launched Wings

Carrier-class hulls (`carrier`, `support_carrier`) ship into a mission with a fixed hangar of small craft. Each wing spawns as 5 independent TUnits sharing one negative `wing_idx` (the counter `_enemy_next_wing_idx` starts at -2 and decrements per wing — keeping enemy wings out of `_finish`'s `wing_idx >= 0` filter while still letting `_wing_craft(idx, team)` group them). All craft set `team = 1`, `is_wing = true`, and `parent_id` to the parent carrier; they share player airframes (same `WING_STATS`, `WEAPONS_TABLE`, `WING_ORDNANCE`). At spawn `_new_enemy_wing` knocks attack and defense down by `ENEMY_WING_ATK_MUL = 0.85` and `ENEMY_WING_DEF_MUL = 0.95` and divides per-craft `attack_power` by `max_craft` so the 5-craft split mirrors the player and a parity wing plus a perked pilot consistently wins out.

**Composition** — bay-respecting, anchored on a 2:1:1 (Fighter : Heavy Fighter : Bomber) ratio. Bay weights: Fighter = 1, Heavy Fighter = 2, Bomber = 2.

| Parent class    | Bays | Composition (F / HF / B) | Bay total |
|-----------------|------|--------------------------|-----------|
| Carrier         | 6    | 2 / 1 / 1                | 6 |
| Support Carrier | 4    | 2 / 1 / 0                | 4 |

Roster lives in `ENEMY_HANGAR_COMPOSITION` (`TacticalView.gd`); populated in `_spawn_enemy_hangar(parent)` whenever `_new_enemy()` mints a carrier-class hull.

**Launch cadence** — `_tick_enemy_hangar(parent, delta)` runs each frame from `_move_enemy`. Once any team-0 unit is within `ENEMY_LAUNCH_TRIGGER_RANGE = 1500 px` of the parent, the parent launches one ready wing every `ENEMY_LAUNCH_INTERVAL = 3.0 s`. Wings start docked with a `0.4 s × slot_index` stagger so the first wave drips out instead of arriving in one burst.

**AI** — `_move_enemy_wing(wing, delta)` runs a small state machine on `ai_state`: `patrol` (loiter ~280 px around parent) → engage when a target lands inside `detect_range` → `rtb` when hull ≤ `ENEMY_WING_RTB_HULL = 0.30` or every weapon is dry → dock at parent for the same `REARM_TIME + REPAIR_TIME_SCALE * damage` interval as the player. Bombers prefer capital-class friendlies (player carrier, NPC capitals); fighters and heavy fighters prefer player wings, falling through to capitals.

**Pilot perks** — enemy launched wings carry tier-scaled perks driven by `WarStateManager.supply_tier` (the *player's* logistical strength, 1–4). The scaling is inverted: a winning player faces conscripts, a losing player faces seasoned veterans. Perks are rolled once per wing on a primed dummy `TUnit` template via `_apply_enemy_wing_perks`, then the perk flags are copied to every craft of the wing so combat hooks treat enemy and player wings uniformly. (`turn_fighter` re-applies its `turn_rate *= 1.25` on each craft because each craft seeds its own turn rate from `WING_STATS`.)

| `supply_tier` | Enemy wing perks |
|---|---|
| 4 (player winning) | none (stock) |
| 3 | 30% chance of 1 perk |
| 2 | 1 perk (guaranteed) |
| 1 (player losing) | 1 perk + 50% chance of a 2nd |

**Eligible perks** — passive combat hooks only: `ACE_PILOT`, `DEAD_EYE`, `TURN_FIGHTER`, `HUNTER`, `VETERAN`. `IRON_GUT` is excluded (per-wing once-per-mission survivability — not meaningful for enemy wings).

**Airframe filtering** — `HUNTER` is only added to the pool for `BOMBER` / `HEAVY_FIGHTER` (the wings that actually engage capitals). `DEAD_EYE` is skipped on `BOMBER` (no missile rack). The rest apply to any small craft. Sampling is without replacement from the airframe-eligible pool.

**Parent death** — wings still docked when their parent dies burn with it (`_apply_damage` zeroes their hull and spawns explosions). Airborne wings with `parent_id == <dead carrier>` flip feral: they keep their target preferences and fight to the death (no RTB, no refit option).

**Rendering** — enemy small craft fly the same silhouettes as player wings; `_draw_unit` routes any `team == 1 and is_wing` unit through `_blip_wing(sp, facing, unit.unit_type, C_ENEMY)`. No new blip functions, just the danger-red palette swap.

**Strategic feedback** — small-craft kills are mission-local: they do **not** appear in `_ENEMY_TYPE_TO_CLASS` and never decrement the sector's `enemy_fleet`. Only carrier-class (and `is_npc_capital`) kills feed the war state — and they now **stream continuously during the engagement** rather than being applied as a single batch at mission end. On each confirmed capital death `_apply_damage` appends the one-class delta to `_pending_war_kills` (enemy) / `_pending_war_losses` (NPC ally); `_flush_pending_kills()` (a ~2 s timer, plus on jump) applies the pending deltas to the **current** sector via `WarStateManager.apply_mission_kills` / `apply_friendly_losses`. Whether a flush also flips the occupied sector mid-fight is **per-mission** (`eval_flip` arg, `TacticalView._flip_suppressed_for_mission()`): SWEEP / INTERCEPT / ambient flip live (the fleet thins in real time and can flip underfoot — surfaced as a `(COMBAT)` war-tick chip); DEFEND / RELIEVE / BATTLE / STRIKE / CARRIER_STRIKE record the roster change but defer the flip to resolution (`_settle_occupied_flip` → `evaluate_flip_now`) so the debrief banner and persisted control always agree. The war sim's `_is_exempt` keeps the global production / flip-away pass off the active sector regardless. Escaped primaries (CARRIER_STRIKE / STRIKE jump-outs) are erased, not killed, so they are never streamed; a double-count guard keeps already-streamed kills from being re-applied at mission resolution.
