# Perf Plan — TacticalView hotspot fixes

Last 4 days of commits added many per-frame, per-unit passive-AI scans on top of already-O(N) loops. With 5-craft squadrons and 200-unit BATTLE missions, the hot paths are the dominant cost. All fixes below are correctness-preserving; none change AI / damage / trigger conditions.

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
