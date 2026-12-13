# Perf Plan — TacticalView hotspot fixes

Last 4 days of commits added many per-frame, per-unit passive-AI scans on top of already-O(N) loops. With 5-craft squadrons and 200-unit BATTLE missions, the hot paths are the dominant cost. All fixes below are correctness-preserving; none change AI / damage / trigger conditions.

> **2026-12-13 — where these functions live now.** Every hot path named below was a `TacticalView` method when this plan was written; RefactorPlan Phase 4 moved the bodies into `scripts/sim/` modules (de-underscored, `static`, first argument `view`) and left one-line forwarders on the view, so the names below still resolve as written but no longer name the defining site. The mapping for the names used in this file: the `_try_*` wing passive triggers, `_fire_split_s` and `_gunship_protectee` → `WingCombat`; `_advance_projectiles` → `Projectiles`; `_update_weapons` / `_find_target_for_weapon` → `CombatResolution`; `_carrier_broadside_threat` / `_player_cluster_centroid` / `_carrier_standoff_drift` / `_try_carrier_pd_curtain` → `CarrierAuto`; `_pick_enemy_wing_target` / `_nearest_in_range` / `_capital_ai_step` → `EnemyAI`; `_update_visibility` → `Fog`. What did **not** move: `_wing_craft`, `_wing_leader`, `_move_wing`, `_bucket_unit_candidates`, `_bucket_nearest`, `_apply_hazard_pushback` and `_update_scan_node_reveals` are still TacticalView methods. Neither did the caches, buckets and grids the moved code reads (`_wing_index`, `_enemy_proj_bucket` / `_friendly_proj_bucket`, `_grid_t0` / `_grid_t1`, `_capital_ids`) — which is why the modules take the view as `view`.

## #1 — Wing index dict (O(1) `_wing_craft` / `_wing_leader`)

**Problem.** `_wing_craft(wing_idx, team)` walks all of `_units.values()` and filters by `wing_idx`. Called 4–6× per leader per frame from every passive trigger (`_try_fire_dive_boost_for`, `_try_fire_torpedo_salvo_for`, `_try_fire_flak_cloud_for`, `_try_fire_cloak_for`, `_fire_split_s`, `_try_hf_dive_strike`, `_try_bombing_run`, plus every `_wing_leader` indirectly). With 30 small-craft wings → hundreds of full-roster scans per frame.

**Fix.** Maintain `var _wing_index: Dictionary = {}` keyed on `Vector2i(team, wing_idx)` → `Array[TUnit]`. Register on spawn (`_spawn_player_craft`, `_new_enemy_wing` — the two sites that create wing TUnits). Mission boundary clears naturally because TacticalView re-instantiates per mission. Read path filters `hull > 0.0` (≤5 craft per array, trivial cost). Capitals use `_wing_index` too (single-craft array).

## #2 — Leader-only gating for passive triggers

**Problem.** `_move_wing` runs every frame for every craft; passive helpers (`_try_passive_flak_cloud`, `_try_passive_split_s`, `_try_passive_scout_ping`, `_try_stealth_dagger_cloak`) all evaluate the leader's charge and stamp on every craft. For a 5-craft wing the trigger evaluation runs 5× per frame, but the actual fire happens once.

**Fix.** Add `if u.craft_idx != 0: return` inside each helper that gates on leader charges. Skipped helpers: `_try_bombing_run` and `_try_hf_dive_strike` (per-craft EGRESS/EXTEND state machines mean each craft must run them). Capital triggers (`_try_passive_siege`, `_try_passive_long_lance`, `_try_passive_pd_surge`) are no-op on followers because capitals are single-craft.

## #6 — In-place projectile pruning

**Problem.** `_advance_projectiles` allocates `var alive: Array = []` every frame, appends survivors, then reassigns `_projectiles = alive`. With hundreds of in-flight rounds → measurable GC pressure plus N appends per frame.

**Fix.** Reverse-iterate `_projectiles` and `remove_at(i)` in place when a projectile dies, impacts, or is intercepted. No allocation, fewer copies.

## #3 — Spatial hash for nearest-unit queries (planned)

**Problem.** `_pick_enemy_wing_target`, `_nearest_in_range`, `_nearest_team_unit`, `_nearest_visible_enemy`, `_nearest_enemy_to_carrier` all walk all `_units.values()`. With 80+ capitals each scanning 200 units → ~16k comparisons/frame.

**Fix.** Build a 1024 px grid bucket of all live units (per team) once per frame in `_update_visibility` (already iterating everyone). `_nearest_*` query 3×3 ring of buckets. Keep an unbounded fallback for callers without a max range.

## #4 — Bucketed projectile scan cache (planned)

**Problem.** Projectile-list scans in `_try_passive_flak_cloud`, `_try_passive_pd_surge`, `_try_carrier_pd_curtain`, plus `_advance_projectiles` itself → 12+ full passes per frame.

**Fix.** In `_advance_projectiles`, build `_inbound_missiles_by_bucket` once per frame. PD/Surge/Flak query the bucket near their own position.

## #5 — Memoize carrier scans (planned)

**Problem.** `_carrier_broadside_threat` and `_player_cluster_centroid` recompute the entire fleet every frame. Targets don't move appreciably at carrier velocities.

**Fix.** Cache results for ~0.2s (`cache_until = _mission_time + 0.2`).

## #7 — Cache capital list for hazard pushback (planned)

**Problem.** `_apply_hazard_pushback` filters all units to find capitals every frame.

**Fix.** Maintain `_capital_ids: Array[int]` updated on spawn/death only. Cache `_asteroid_hazards` filter once at `_spawn_hazards`.

## #8 — Misc cleanups (planned)

- `_update_scan_node_reveals` early-out when `_scan_nodes.is_empty()`.
- Replace `dict.get(key, default)` with direct `dict[key]` in passive-trigger sites where keys are guaranteed-present.

## Order of execution

1. #1 (wing index dict) — biggest single win, prerequisite for #2 efficiency gains
2. #2 (leader-only gating) — surgical, compounds with #1
3. #6 (in-place projectile pruning) — surgical
4. #7 (capital list cache) — small, isolated
5. #5 (memoize carrier scans) — small, isolated
6. #3 (spatial hash) — bigger structural change
7. #4 (projectile bucket cache) — depends on #3 grid infrastructure
8. #8 (misc cleanups)

---

# Round 2 — measure-first pass (instrument, then fix)

Round 1 fixes had landed (commit `2c6aecd`) but the tactical screen was still ~15 fps with 93 units at zoom 0.16. Instead of guessing the next bottleneck, the round started by **instrumenting per-section frame cost** behind an F3 toggle (overlay) and F11 dump (rolling 120-frame ring buffer). Numbers below are mean µs from the F11 dump on the same scene.

## Instrumentation

- Added `_perf_hud_visible` field + F3 keycode toggle (next to existing F11 dump binding).
- Wrapped `_process` sub-sections: `ai_friendly` / `ai_enemy` (split from old `move`), `hazard`, `weapons`, `projectiles`, `dock_repair`, `mission`, `fog`.
- Wrapped `_draw_world` sub-sections: `draw_grid`, `draw_hazards`, `draw_overlays`, `draw_detect_arcs`, `draw_trails`, `draw_units`, `draw_ghosts`, `draw_projectiles`, `draw_effects`. Plus `draw_hud`, `draw_minimap` at outer level.
- `_draw_perf_hud` drawn AFTER `draw_total` ends so the overlay's own cost doesn't pollute its own measurement. Cost when disabled: a single bool check.

## Baseline → final (93 units, zoom 0.16, BATTLE-ish scene)

| Section          | Round 1 final | Round 2 final | Δ        |
|------------------|--------------:|--------------:|---------:|
| weapons          | 26.6 ms       | 8.4 ms        | **–18.2** |
| draw_grid        | (16.9 of 17 ms untimed) | 0.6 ms | **–16.3** |
| draw_detect_arcs | 4.7           | 1.3           | –3.4     |
| draw_trails      | 3.7           | 0.9           | –2.8     |
| draw_units       | 3.2           | 2.5           | –0.7     |
| ai_friendly      | 4.2           | 3.7           | –0.5     |
| ai_enemy         | 1.6           | 1.3           | –0.3     |
| fog              | 1.2           | 1.4           | +0.2     |
| draw_hud         | 5.0           | 3.8           | –1.2     |
| draw_minimap     | 1.3           | 1.1           | –0.2     |
| **TOTAL**        | **67.4 ms (15 fps)** | **25.0 ms (40 fps)** | **–42.4 ms** |

## What shipped

### R2-1 — Route `_find_target_for_weapon` through the bucket grid (C1)

**Problem.** Every weapon, every frame, walked `_units.values()` to find a target. With 93 units × ~6 weapons/unit = ~52k comparisons/frame. Dominated the compute side at 26.6 ms.

**Fix.** Replaced the inner `for cand in _units.values()` walk with a bucket-ring scan of the opposite-team grid (`_grid_t0` / `_grid_t1`) already rebuilt every frame in `_update_visibility`. Same `radius_buckets` math as the existing `_bucket_nearest` helper, but applies the weapon's full filter set (arc, capital-only, cloak, fog) per-candidate. Sees ≤1-frame-stale positions — same staleness contract every other bucket caller accepts. Result: 26.6 → 8.8 ms.

### R2-2 — Batch `_draw_grid` into one `draw_multiline`

**Problem.** ~880 individual `draw_circle(sp, 1.2)` calls per frame at zoom 0.16, one per 200 px world cell. At zoom 0.045 (full map) ~7000 calls. Each circle is a separate canvas command — ~17 ms/frame just for the grid background.

**Fix.** Build a single `PackedVector2Array` of 2-point segments (one segment per cell, 1.6 px long), then `draw_multiline(pts, C_GRID, 1.2)` once. Visually identical (the segment reads as a dot at all zooms). Skip entirely below `LOW_ZOOM_GATE` where dots collapse to single-pixel haze. Result: 16.9 → 0.6 ms.

### R2-3 — Trails: `draw_polyline_colors` instead of 6× `draw_circle` per unit

**Problem.** Each unit's 6-dot fade trail = 6 `draw_circle` calls/frame. 93 units × 6 = 558 canvas commands just for trails.

**Fix.** Build a single `PackedVector2Array` (newest→oldest) plus a `PackedColorArray` for the alpha fade, then one `draw_polyline_colors(pts, cols, trail_scale)` per unit. Preserves the F1 newest→oldest alpha gradient; gives up the per-dot radius fade (constant-width line instead). 558 → 93 calls. Result: 5.3 → 0.9 ms.

### R2-4 — Detect arcs: skip wing followers (`craft_idx != 0`)

**Problem.** Each friendly wing draws 5 nearly-identical detect arcs (one per craft), all overlapping within a few px. Visually a single fatter arc; perf-wise 5× the work.

**Fix.** Added `if unit.is_wing and unit.craft_idx != 0: continue` to the detect-arc loop. Capitals and the carrier (non-wing) still draw normally. Result: 5.2 → 1.3 ms.

### R2-5 — D1/D2 on-screen culls (low-impact at mid-zoom, kept for high-zoom benefit)

Added bounding-box cull on detect arcs and 40 px screen-margin cull on trails. At zoom 0.16 the fleet fits on screen so nothing got culled — the culls cost ~0 and saved ~0 in this scene. Kept anyway: at zoom 1.0+ (close-in tactical view) most units sit off-screen and the culls do real work.

## Not shipped (next pass)

- **C2** — `attacker_count` field on TUnit, increment/decrement on `target_id` change; collapses `_count_visible_attackers(wing)` from O(N) to O(1).
- **C3** (remainder) — Route `_nearest_visible_enemy`, `_nearest_team_unit` through `_bucket_nearest`. Kept unbounded today — the "hunt" fallback callers want full reach when nothing is nearby.
- **C6** — Cache `_in_nebula` per-unit per-frame during the visibility pass.
- **draw_hud p95** — 26 ms outlier worth investigating (rosette / inspect tooltip).

Together C2+C3 should chip ~3-4 ms off `weapons` + `ai_friendly`; that's the path to 60 fps if it matters.

---

# Round 3 — finish Round 1 #3 / #5 / #7 / #8

Round 2 picked off the two dominant fires (weapons targeting, grid draw) and Round 1 had already shipped #1 / #2 / #6. This pass closes the remaining Round 1 punch list. Numbers below are mean µs from a 93-unit BATTLE-ish scene at zoom 0.16, same scene Round 2 measured.

## What shipped

### R3-1 — `_bucket_unit_candidates` helper + three callers (folds R1#3 + R2-C4 + R2-C3)

**Problem.** Three per-frame hot paths still walked `_units.values()`:
- `_player_cluster_centroid(from, radius)` — called from `_carrier_standoff_drift` every frame the carrier is in trigger range.
- `_gunship_protectee(gunship)` — every airborne gunship every frame.
- `_carrier_broadside_threat(carrier)` — every frame the cache misses (0.2s memoization, but full walk on the cold tick).

**Fix.** New helper `_bucket_unit_candidates(from, team, max_dist) -> Array` queries the existing per-team grid (`_grid_t0` / `_grid_t1`, rebuilt every frame in `_update_visibility`) with the same `radius_buckets = ceil(max_dist / _GRID_BUCKET) + 1` ring math as `_bucket_nearest`. Returns the list of live, undocked units within `max_dist`; callers apply their own per-unit filters (eligibility, fog, capital-class, hull weighting).

- `_player_cluster_centroid` — bucket the team-0 candidates inside `radius`, then hull-weight the centroid as before.
- `_gunship_protectee` — bucket the same-team candidates inside `GUNSHIP_SCREEN_RADIUS`, then filter eligible (carrier / NPC capital / Bomber / HF wing).
- `_carrier_broadside_threat` cache-miss path — bucket the team-1 candidates inside `BROADSIDE_TRIGGER_RANGE`, then capital + fog filter; heaviest-then-nearest scoring preserved.

Stale-by-≤1-frame contract is the same one `_bucket_nearest` already accepts. No behavioral change visible to the player.

The two unbounded fallbacks (`_nearest_visible_enemy`, `_nearest_team_unit`) were intentionally NOT routed — their callers (hunt AI, no-target fallback picks) want full-map reach when nothing is nearby and the bounded bucket query can't service that without an expanding-radius retry. Kept unbounded; tagged C3-remainder above.

### R3-2 — Lazy `_capital_ids` cache for `_apply_hazard_pushback` (R1#7)

**Problem.** `_apply_hazard_pushback` ran every frame and walked all `_units.values()` to filter capitals (player carrier excluded). Inside that walk: `_is_capital` (string match) + `is_carrier` + hull/dock/speed gates per unit. At 93 units this scales linearly even when only a handful actually take pushback.

**Fix.** Maintain `_capital_ids: Array[int]` rebuilt lazily — `_capital_ids_built_until` is a deadline; when `_mission_time` crosses it, rebuild and bump 1.0s forward. Per-frame iteration is then `for id in _capital_ids: ... a = _units[id]`. Robust to mid-mission spawn waves (DEFEND reinforcements, CARRIER_STRIKE jump-ins) without instrumenting every spawn site — the 1s rebuild catches new capitals within a frame's pushback grace period. Dead/erased ids filtered by `id in _units` guard.

### R3-3 — `_update_scan_node_reveals` early-out (R1#8)

**Problem.** Cosmetic; the call site already gates on `not _scan_nodes.is_empty()`. The inner early-out is defense-in-depth — cheap belt-and-suspenders against future callers that might skip the gate.

**Fix.** `if _scan_nodes.is_empty(): return` at the top of the function.

## Found pre-shipped

- **R1#4** — `_enemy_proj_bucket` / `_friendly_proj_bucket` are rebuilt in `_advance_projectiles` and consumed by the passive-trigger sites. Already in.
- **R1#5** — `bs_threat_cache_until` (0.2s) and `pcc_cache_until` (0.2s) per-carrier caches are already in place; the cache-miss bucketing (R2-C4) is what folded into R3-1.

## Status of the Round 1 punch list

| # | Item | Status |
|---|---|---|
| 1 | Wing index dict | shipped (Round 1 / 2c6aecd) |
| 2 | Leader-only passive gating | shipped (Round 1) |
| 3 | Spatial hash for nearest queries | shipped (Round 1 partial + Round 3 finish — 3 callers) |
| 4 | Bucketed projectile scan cache | shipped (Round 1) |
| 5 | Memoize carrier scans (0.2s) | shipped (Round 1 caches + Round 3 cache-miss bucketing) |
| 6 | In-place projectile pruning | shipped (Round 1) |
| 7 | Capital list cache for hazard pushback | shipped (Round 3) |
| 8 | Misc cleanups | shipped (Round 3) |

---

# Round 3 — multiplayer scale (2026-10-24)

A 4v4 is a different shape of load from the 200-hull BATTLE the rounds above
targeted. BATTLE is mostly capitals on two sides with ONE player fleet; a 4v4
is **eight player fleets** — 8 carriers + 32 wings × 5 craft = **168
weapon-bearing, order-driven craft**. Several costs that are O(units) in
single-player become O(players × units) in a match, and nothing in `PerfBench`
has a notion of a roster, so none of it was visible before.

It also has a harder deadline. Single-player misses a frame; a lockstep client
that cannot hold 30 Hz **stalls the tick barrier for every other player**.
The budget is 33.3 ms/tick, and the starting point was over it.

Measured with `tests/perf/MpPerfBench.tscn -- 4v4 8` (168 hulls, 300 sim ticks
of sustained contact). It steps a FIXED tick count rather than sampling frames
— frame sampling is not comparable across runs, because a faster build reaches
a deeper engagement in the same 180 frames and then looks worse than it is.

| | before | after |
|---|---|---|
| **sim tick** | **41.05 ms** | **14.14 ms** |
| └ weapons | 17.26 | 6.77 |
| └ ai_friendly | 4.66 | 2.24 |
| └ ai_enemy | 5.35 | 2.18 |
| └ fog | 2.63 | 1.85 |
| render frame | 64.74 ms | 9.32 ms |

Single-player (`PerfBench`, 97 hulls) improved too — 4105 → 3949 µs/frame — and
the 200-tick state hash is byte-identical at every step, so none of this changed
the simulation.

## #R3-1 — One weapon broad-phase per attacker, not per hardpoint

**Problem.** `_update_weapons` called `_find_target_for_weapon` per *hardpoint*.
Each call walked the spatial hash from scratch and re-applied the hull / dock /
fog / cloak filters to every candidate, so a 5-hardpoint unit paid 5 grid walks
and 5× the candidate filtering for 5 answers drawn from nearly the same set —
~840 grid walks and ~70k candidate evaluations per tick at 168 units.

**Fix.** Three passes per attacker: tick cooldowns and compute the widest
effective reach; **one** broad-phase gather applying the weapon-independent
filters, keeping distances; then a per-hardpoint narrow phase over that list
testing only range, arc and the torpedo capital-only rule. Scratch buffers are
reused across attackers.

Two details keep it bit-identical: the narrow phase rechecks hull/dock (the
gather runs before any of the unit's hardpoints fire, and cannons resolve
instantly, so an earlier hardpoint can kill a candidate the later ones still
reference), and `_effective_weapon_range` is shared by both phases so they can
never disagree about reach.

## #R3-2 — Per-side array of visible opponents

**Problem.** `_pick_enemy_wing_target`, `_nearest_visible_enemy` and
`_bomber_pick_capital` each walked a Dictionary of visible ids (or all of
`_units`) and resolved every id back to a TUnit. They run **per craft per
tick** — 128 followers × ~84 candidates ≈ 10k redundant Dictionary lookups a
tick. `move_follower` measured 57 µs/call, almost all of it here.

**Fix.** `_update_visibility` already knows the answer, so it now also
materialises `_vis_units_by_team[t]` — an array of the opposing units side `t`
can see, hull/dock filtered, in `_units` order (one canonical order, so
nearest-target tie-breaking stays stable). The id sets remain the membership
test; the array is the iteration surface.

The fog-limited weapon gather reuses the same array instead of walking the
spatial hash and re-testing fog membership per candidate — a fog-limited
attacker can only ever shoot what its side can see.

## #R3-3 — Visibility pair loop early-out

**Problem.** `_update_visibility` is 84 × 84 pairs per tick and computed a
distance plus two `Dictionary.has()` lookups for every pair, even once both
directions were settled. In a brawl most units are mutually visible within a
few ticks, so most of that work re-derived a known answer.

**Fix.** Track per-enemy `e_done` and a `f_seen` byte array; skip the pair
entirely when neither direction can still learn anything.

## #R3-4 — Budgeted lockstep catch-up

**Problem.** `MAX_ADVANCES_PER_CALL = 8` let a client close a gap in one frame.
At ~23 ms/tick that is a ~185 ms frozen frame — and that frame's own input is
then late, which can feed the next stall.

**Fix.** Catch-up is bounded by wall-clock budget first (`CATCHUP_BUDGET_USEC`,
~8 ms) and tick count second, always allowing the first tick through so a heavy
match runs slow rather than stopping. This governs how many *confirmed* ticks
are consumed per frame, never whether one runs — pacing is local, the barrier
decides correctness, so two clients may pace differently and stay in lockstep.

## #R3-5 — MP roster panel in one pass

Live-craft counts were recomputed by walking all units **per player row**
(O(players × units) every frame); now counted once for all rows.
`multiplayer.get_peers()` is likewise fetched once per panel rather than per row.

## Tooling fixed along the way

- `_perf_dump` silently dropped any phase missing from its hard-coded order
  list, so ad-hoc instrumentation looked like it measured nothing. Unknown
  phases are now appended under a `*` marker.
- `PerfBench.gd` had not parsed since `MissionData.threat_level` became a
  String — the single-player bench was unrunnable.
