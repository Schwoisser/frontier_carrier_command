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
