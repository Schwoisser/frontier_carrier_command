extends "res://tests/TestBase.gd"

# =============================================================================
#  TestMissionSpawn — characterisation of the mission spawn builders.
#
#  Written for RefactorPlan Phase 4 step 16 ("MissionState bundle →
#  sim/MissionSpawner.gd", 1,351 lines, 34 shared vars), which the plan calls
#  the biggest win and the highest risk left in the file. Its stated blocker:
#  "ZERO tests on all ten _spawn_<type> builders — the single biggest coverage
#  gap in the sim."  This suite is that gate.
#
#  WHY THESE ARE DANGEROUS TO MOVE
#  --------------------------------
#  Every builder threads ONE seeded RandomNumberGenerator through a FIXED call
#  sequence. `_new_enemy` / `_new_npc_friendly` each draw exactly one
#  `rng.randf()` for `patrol_angle`, and `_lay_fleet_line` draws two
#  `randf_range`s per ship before that. Hoisting a loop, adding an early
#  return, merging two branches or reordering two spawn calls shifts every
#  LATER unit's patrol angle — and `_next_id` assignment order is folded into
#  `compute_state_hash`. Either one desyncs a lockstep match from tick 1 while
#  still "looking random" locally.
#
#  WHAT IS PINNED
#  --------------
#  Per builder: unit count, a (team, unit_type) histogram, the first N units'
#  (id, rounded position, team, unit_type, ai_state) IN SPAWN ORDER, the
#  post-call `_next_id`, every mission-bookkeeping field the builder writes
#  (`_station_id`, `_depot_ids`, `_escort_id`, `_escort_dest`, `_scan_nodes`,
#  `_wave_data`, `_logistic_transport_ids`, `_resupply_transport_ids`, the
#  `_intercept_*` counters, `_primary_id`, `_command_target_id`) — those fields
#  are exactly the ones step 16 proposes to bundle into `MissionState`, so they
#  are the seam — plus reproducibility: the same seed and sector lay the
#  identical battlefield twice, and a different sector lays a different one.
#
#  RNG DISCIPLINE is pinned directly wherever a builder takes a caller-supplied
#  RNG (`_new_enemy`, `_new_npc_friendly`, `_lay_fleet_line`,
#  `_spawn_defend_wave_at`, `_build_defend_waves`): the post-call `rng.state`
#  is compared against a reference RNG replaying the documented draw sequence,
#  so an added, skipped or reordered draw fails even when the positions happen
#  to match. For the builders that mint their own RNG internally, the SimRandom
#  key chain is replayed instead (`_spawn_escort`'s interceptor count, the
#  SWEEP ambush roll, the DEFEND wave origin jitter and flank flip) — the same
#  technique `TestEnemyAI` uses for the enemy launch scatter.
#
#  NOT A MIRROR. No layout formula is reimplemented and asserted against a
#  local copy — every builder is driven for real on a mounted `TacticalView`,
#  and positions are read back as anchor BANDS derived from the live constants
#  (`TV.WORLD_W`, `TV.DEFEND_BASTION_AX`, `TV.RELIEVE_ALLY_STANDOFF`,
#  `TV.RESUPPLY_LANE_END_FRAC`, …) plus the builder's own documented jitter
#  width. Where a hand-typed number appears it is a literal that lives in no
#  table at all (the 0.52·W SWEEP anchor, the 0.7 garrison thinning, the 2400
#  RECON ring, the 220 px convoy pitch) — pinning those is the point.
#
#  THREE THINGS THAT LOOK LIKE BUGS are pinned AS OBSERVED and flagged inline,
#  never silently blessed as correct. Search this file for "SUSPECT".
# =============================================================================

const TV = preload("res://scripts/ui/TacticalView.gd")
const TacticalScene = preload("res://scenes/TacticalView.tscn")
const SimRand = preload("res://scripts/net/SimRandom.gd")

const SEED: int = 0x5EED_5A1E
const SECTORS: int = 18

# Every builder starts from this id so the id block it claims is readable in a
# failure message ("9000..9006") instead of wherever the mounted sector's own
# spawn happened to leave the counter.
const ID0: int = 9000

# The sector every builder is armed against unless a test says otherwise.
const SECT: int = 3
const SECT_B: int = 7   # a second sector, for the "seed actually varies" pin


func _init() -> void:
	super("MissionSpawn")


func run() -> void:
	GameManager.new_campaign(SECTORS, SEED)
	var v := _mount()

	_test_builder_surface()

	# The two RNG primitives every builder is threaded through.
	_test_new_enemy_draw_count(v)
	_test_new_npc_friendly_draw_count(v)
	_test_lay_fleet_line_draw_order(v)
	_test_cap_sector_fleet(v)

	# The ten mission builders.
	_test_spawn_intercept(v)
	_test_spawn_sweep_open(v)
	_test_spawn_sweep_ambush(v)
	_test_spawn_defend_standard(v)
	_test_spawn_defend_critical(v)
	_test_build_defend_waves(v)
	_test_spawn_recon(v)
	_test_spawn_battle_mixed(v)
	_test_spawn_battle_cruiser_line(v)
	_test_spawn_battle_carrier_duel(v)
	_test_spawn_battle_primary_fallback(v)
	_test_spawn_relieve(v)
	_test_spawn_escort(v)
	_test_spawn_escort_resupply_fallback(v)
	_test_spawn_escort_resupply_nebula(v)
	_test_spawn_logistic_strike(v)

	# The shared fleet / ambient builders.
	_test_spawn_enemy_fleet(v)
	_test_strike_posture(v)
	_test_spawn_sector_fleets(v)

	# The wave helpers.
	_test_split_wave(v)
	_test_spawn_defend_wave_at(v)
	_test_spawn_next_wave_standard(v)
	_test_spawn_next_wave_critical_flank(v)
	_test_spawn_next_wave_pincer(v)
	_test_spawn_next_wave_exhaustion(v)

	_unmount(v)
	GameManager.new_campaign(SECTORS, SEED)


# ---------------------------------------------------------------------------
# Harness — same mount/unmount shape as TestEnemyAI / TestUnitFactory.
# ---------------------------------------------------------------------------

func _mount() -> Node:
	var view: Node = TacticalScene.instantiate()
	view.set_process(false)
	(Engine.get_main_loop() as SceneTree).root.add_child(view)
	return view


func _unmount(view: Node) -> void:
	(Engine.get_main_loop() as SceneTree).root.remove_child(view)
	view.free()


# Blank battlefield + blank mission bookkeeping. Mounting the scene loads a
# real sector, so everything a builder writes has to be zeroed before it runs,
# or the snapshot reads the mount's leftovers.
func _blank(v: Node) -> void:
	v._units.clear()
	v._wing_index.clear()
	v._projectiles = []
	v._hazards = []
	v._asteroid_hazards = []
	v._jump_flashes = []
	v._scan_nodes = []
	v._next_id = ID0
	v._primary_id = -1
	v._carrier_id = -1
	v._carrier_ids.clear()
	v._mission_owner = -1
	v._sim_tick = 0
	v._mission_time = 0.0
	v._station_id = -1
	v._escort_id = -1
	v._escort_dest = Vector2.ZERO
	v._depot_ids.clear()
	v._depot_initial_count = 0
	v._wave_data.clear()
	v._wave_num = 0
	v._wave_timer = 0.0
	v._all_waves_spawned = false
	v._command_target_id = -1
	v._logistic_transport_ids.clear()
	v._logistic_escaped = 0
	v._resupply_transport_ids.clear()
	v._resupply_delivered = 0
	v._intercept_initial = 0
	v._intercept_escaped = 0
	v._intercept_border_sector = -1
	v._intercept_outcome_tier = -1
	v._visible_enemy_ids.clear()
	v._visible_friendly_ids.clear()
	v._vis_units_by_team[0] = []
	v._vis_units_by_team[1] = []


# Arm the view with a mission and a blank battlefield. Returns the MissionData
# so a test can tweak a field before building.
func _arm(v: Node, mtype: int, efleet: Dictionary = {}, ffleet: Dictionary = {},
		archetype: int = 0, critical: bool = false,
		sector_idx: int = SECT) -> MissionData:
	var m := MissionData.new()
	m.mission_type = mtype
	m.target_sector_idx = sector_idx
	m.enemy_fleet_snapshot = efleet
	m.friendly_fleet_snapshot = ffleet
	m.archetype = archetype
	m.is_critical = critical
	v._mission = m
	v._current_sector_idx = sector_idx
	_blank(v)
	return m


# The structural snapshot. Serialised to a String rather than compared as a
# Dictionary so a failure prints the diff and so key ORDER (= spawn order) is
# part of the comparison.
func _snap(v: Node, head_n: int = 8) -> String:
	var hist: Dictionary = {}
	var head: Array = []
	var i: int = 0
	for u in v._units.values():
		var key: String = "%d/%s" % [int(u.team), String(u.unit_type)]
		hist[key] = int(hist.get(key, 0)) + 1
		if i < head_n:
			head.append("%d@(%d,%d) t%d %s %s" % [
				int(u.id), roundi(u.position.x), roundi(u.position.y),
				int(u.team), String(u.unit_type), String(u.ai_state)])
		i += 1
	return "n=%d next=%d prim=%d hist=%s head=%s" % [
		v._units.size(), int(v._next_id), int(v._primary_id),
		str(hist), str(head)]


# Build twice from the same armed state and assert the battlefield is
# byte-identical, then build once more against a DIFFERENT sector and assert it
# is not — the second half is what proves `_sector_seed()` is actually reached
# (a builder that accidentally lost its seed would still pass the first half).
func _reproducible(v: Node, label: String, build: Callable) -> void:
	_blank(v)
	build.call()
	var a: String = _snap(v)
	_blank(v)
	build.call()
	eq("%s lays the identical battlefield twice" % label, _snap(v), a)

	# Re-seed against a DIFFERENT sector. The first half alone would still pass
	# for a builder that lost its `_sector_seed()` call entirely; this half is
	# what proves the seed is actually reached.
	var m: MissionData = v._mission
	var keep: int = m.target_sector_idx
	var alt: int = SECT_B if keep != SECT_B else SECT
	m.target_sector_idx = alt
	v._current_sector_idx = alt
	_blank(v)
	build.call()
	var other: String = _snap(v)
	m.target_sector_idx = keep
	v._current_sector_idx = keep
	ok("%s varies with the sector seed" % label, other != a)


# Every builder claims one contiguous id block starting at the counter's
# pre-call value. This is the half of determinism `compute_state_hash` folds in
# directly, and the half a reordered spawn loop breaks first.
func _ids_contiguous(v: Node, label: String) -> void:
	var expect: int = ID0
	var good: bool = true
	for u in v._units.values():
		if int(u.id) != expect:
			good = false
			break
		expect += 1
	ok("%s assigns ids contiguously in spawn order" % label, good)
	eq("%s leaves _next_id past its block" % label, int(v._next_id),
		ID0 + v._units.size())


func _team_of(v: Node, team: int) -> Array:
	var out: Array = []
	for u in v._units.values():
		if int(u.team) == team:
			out.append(u)
	return out


func _typed(v: Node, team: int, type_key: String) -> Array:
	var out: Array = []
	for u in v._units.values():
		if int(u.team) == team and String(u.unit_type) == type_key:
			out.append(u)
	return out


func _count(v: Node, team: int, type_key: String) -> int:
	return _typed(v, team, type_key).size()


func _unit_at(v: Node, idx: int) -> Variant:
	var i: int = 0
	for u in v._units.values():
		if i == idx:
			return u
		i += 1
	return null


# Shortest signed angle between two bearings. Spelled with wrapf rather than
# the `angle_difference` global so the suite parses on any 4.x the project is
# built against — a parse error here aborts the whole TestRunner.
func _ang_diff(a: float, b: float) -> float:
	return wrapf(a - b, -PI, PI)


func _wing_count(v: Node) -> int:
	var n: int = 0
	for u in v._units.values():
		if bool(u.is_wing):
			n += 1
	return n


# A fake nebula with one centre blob, so `_in_nebula` reports true inside it.
func _nebula(center: Vector2, radius: float) -> Dictionary:
	return {
		"kind": "nebula",
		"center": center,
		"radius": radius,
		"blobs": [{"off": Vector2.ZERO, "r": radius}],
	}


# ---------------------------------------------------------------------------
# Surface — the names step 16 has to keep reachable.
# ---------------------------------------------------------------------------

func _test_builder_surface() -> void:
	# `const X = preload(...)` resolves to the CLASS; reflection needs a
	# Script-typed local or the whole TestRunner aborts at suite construction
	# (docs/conventions.md § Reflection on scripts).
	var sc: Script = TV
	var have: Dictionary = {}
	for mth in sc.get_script_method_list():
		have[String(mth["name"])] = true

	# Verified against the live file, which has shed >2,200 lines since the
	# audit: there is no `_spawn_strike` / `_spawn_carrier_strike` — STRIKE and
	# CARRIER_STRIKE both route through `_spawn_enemy_fleet`, and ESCORT /
	# ESCORT_RESUPPLY share the `_spawn_escort(is_resupply)` entry point.
	var expected: Array = [
		"_spawn_intercept", "_spawn_sweep", "_spawn_defend", "_spawn_recon",
		"_spawn_battle", "_spawn_relieve", "_spawn_escort",
		"_spawn_escort_resupply", "_spawn_logistic_strike",
		"_spawn_enemy_fleet", "_spawn_sector_fleets",
		"_spawn_next_wave", "_spawn_defend_wave_at", "_build_defend_waves",
		"_split_wave",
		# Shared minting / layout helpers the builders are threaded through.
		"_new_enemy", "_new_npc_friendly", "_lay_fleet_line",
		"_cap_sector_fleet", "_apply_strike_posture", "_make_aggressive",
		"_sector_seed", "_sector_spawn_policy", "_spawn_sector_contents",
		# Mission bookkeeping readers that share the step-16 seam.
		"_defend_bastion_pos", "_resolve_intercept_border_sector",
		"_pick_approach_nebula", "_sample_inside_nebula",
		"_force_launch_enemy_hangar", "_closest_point_on_segment",
	]
	for name: String in expected:
		ok("TacticalView still exposes %s" % name, have.has(name))

	# The eleven mission types the dispatch in `_spawn_sector_contents` must
	# keep covering. Pinned on the last member's ordinal so a type cannot be
	# inserted mid-enum (which would corrupt saves) without this failing.
	eq("MissionType still ends at LOGISTIC_STRIKE = 10",
		int(MissionData.MissionType.LOGISTIC_STRIKE), 10)


# ---------------------------------------------------------------------------
# The two RNG primitives.
#
# These assert the NUMBER of draws, not only the result. Both are called from
# inside every builder's spawn loop on ONE shared rng, so an extra or skipped
# draw here shifts every later unit's patrol_angle in the sector.
# ---------------------------------------------------------------------------

func _test_new_enemy_draw_count(v: Node) -> void:
	_arm(v, MissionData.MissionType.SWEEP)

	for type_key: String in ["frigate", "destroyer", "cruiser"]:
		var rng := RandomNumberGenerator.new()
		rng.seed = 0x1234
		var ref := RandomNumberGenerator.new()
		ref.seed = 0x1234
		var u = v._new_enemy(type_key, Vector2(1000.0, 2000.0), rng)
		var want: float = ref.randf() * TAU
		eq("_new_enemy(%s) takes exactly one draw" % type_key, rng.state, ref.state)
		approx("…and spends it on patrol_angle", u.patrol_angle, want)
		eq("…minting a team-1 %s" % type_key, int(u.team), 1)
		eq("…at the requested position", u.position, Vector2(1000.0, 2000.0))
		eq("…anchoring patrol_center there too", u.patrol_center, Vector2(1000.0, 2000.0))
		eq("…in the default patrol state", String(u.ai_state), "patrol")
		approx("…facing the player corridor", u.facing, PI)
		ok("…with weapons populated", u.weapons.size() > 0)
		ok("…and attack_range raised to its longest gun",
			u.attack_range >= v._max_weapon_range(u))

	# A hangar hull draws MORE than one — the hangar roster is minted on the
	# same rng, which is why a carrier can never be hoisted past a frigate.
	_blank(v)
	var crng := RandomNumberGenerator.new()
	crng.seed = 0x1234
	var cref := RandomNumberGenerator.new()
	cref.seed = 0x1234
	var carrier = v._new_enemy("carrier", Vector2(5000.0, 5000.0), crng)
	cref.randf()
	ok("_new_enemy(carrier) draws past its own patrol_angle", crng.state != cref.state)
	# Roster size is faction-dependent (FactionHulls.substitute_role can drop a
	# slot entirely), so the count is asserted as a shape, not a literal: the
	# hangar is whole wings of 5 and nothing but the carrier is left over.
	var wings: int = _wing_count(v)
	eq("…because it mints its hangar on the same rng",
		v._units.size(), 1 + wings)
	ok("…in flights of five", wings > 0 and wings % 5 == 0)
	ok("…at most one wing per roster entry",
		wings / 5 <= 2 + 1 + 1)   # ENEMY_HANGAR_COMPOSITION["carrier"] counts
	eq("…all docked at spawn", _docked_count(v), wings)
	eq("…leaving the carrier first in spawn order", int(carrier.id), ID0)


func _docked_count(v: Node) -> int:
	var n: int = 0
	for u in v._units.values():
		if bool(u.docked):
			n += 1
	return n


func _test_new_npc_friendly_draw_count(v: Node) -> void:
	_arm(v, MissionData.MissionType.BATTLE)
	var rng := RandomNumberGenerator.new()
	rng.seed = 0xBEEF
	var ref := RandomNumberGenerator.new()
	ref.seed = 0xBEEF
	var u = v._new_npc_friendly("cruiser", Vector2(2000.0, 3000.0), rng)
	var want: float = ref.randf() * TAU
	eq("_new_npc_friendly takes exactly one draw", rng.state, ref.state)
	approx("…spent on patrol_angle", u.patrol_angle, want)
	eq("…mints team 0", int(u.team), 0)
	ok("…flagged is_npc_capital", bool(u.is_npc_capital))
	eq("…already advancing", String(u.ai_state), "advance")
	ok("…and aggressive", bool(u.is_aggressive))
	approx("…facing the enemy line", u.facing, 0.0)


func _test_lay_fleet_line_draw_order(v: Node) -> void:
	_arm(v, MissionData.MissionType.BATTLE)
	# Three ships across two classes. No carriers: a carrier would mint its
	# hangar on the same rng and the replay below would have to model it.
	var fleet := {"cruisers": 1, "destroyers": 2}
	var layout: Array = [
		["cruisers",   4000.0, 5000.0, 200.0],
		["destroyers", 3700.0, 5000.0, 200.0],
	]
	var rng := RandomNumberGenerator.new()
	rng.seed = 0xC0FFEE
	var spawned: Array = v._lay_fleet_line(fleet, "enemy", layout, rng)

	# Documented per-ship draw sequence: x jitter, y jitter, then _new_enemy's
	# patrol_angle. Three draws per ship, in layout order.
	var ref := RandomNumberGenerator.new()
	ref.seed = 0xC0FFEE
	for _i in 3:
		ref.randf_range(-60, 60)
		ref.randf_range(-40, 40)
		ref.randf()
	eq("_lay_fleet_line consumed exactly 3 draws per ship, in layout order",
		rng.state, ref.state)

	eq("…minting one unit per ship", spawned.size(), 3)
	eq("…heaviest class first", String(spawned[0].unit_type), "cruiser")
	eq("…then the next layout row", String(spawned[1].unit_type), "destroyer")
	ok("…x within the row anchor + 60 px jitter",
		absf(spawned[0].position.x - 4000.0) <= 61.0)
	ok("…the two destroyers straddle the row centre by row_spread_y",
		absf(absf(spawned[1].position.y - spawned[2].position.y) - 200.0) <= 80.0)

	# "support_carriers" is the one key whose singular is not a rstrip("s").
	_blank(v)
	var rng2 := RandomNumberGenerator.new()
	rng2.seed = 1
	var sc_line: Array = v._lay_fleet_line({"support_carriers": 1}, "friendly",
		[["support_carriers", 1000.0, 1000.0, 200.0]], rng2)
	eq("support_carriers maps to the support_carrier hull",
		String(sc_line[0].unit_type), "support_carrier")
	eq("…on the friendly side", int(sc_line[0].team), 0)


func _test_cap_sector_fleet(v: Node) -> void:
	var under := {"cruisers": 2, "destroyers": 3, "frigates": 4}
	eq("a fleet under the cap passes through untouched",
		v._cap_sector_fleet(under), under)

	var over := {"carriers": 1, "support_carriers": 1, "cruisers": 5,
		"destroyers": 15, "frigates": 30}
	var capped: Dictionary = v._cap_sector_fleet(over)
	var total: int = 0
	for k in capped:
		total += int(capped[k])
	eq("an over-cap fleet is trimmed to SECTOR_FLEET_CAP", total, TV.SECTOR_FLEET_CAP)
	eq("…capitals are preserved heaviest-first", int(capped["carriers"]), 1)
	eq("…support carriers too", int(capped["support_carriers"]), 1)
	eq("…cruisers too", int(capped["cruisers"]), 5)
	eq("…destroyers too", int(capped["destroyers"]), 15)
	eq("…and the frigate swarm absorbs the trim", int(capped["frigates"]), 18)


# ---------------------------------------------------------------------------
# 1. INTERCEPT
# ---------------------------------------------------------------------------

func _test_spawn_intercept(v: Node) -> void:
	var fleet := {"frigates": 5}
	var m := _arm(v, MissionData.MissionType.INTERCEPT, fleet)
	v._spawn_intercept(fleet)

	eq("INTERCEPT spawns one probe per sector frigate", v._units.size(), 5)
	eq("…all frigates", _count(v, 1, "frigate"), 5)
	_ids_contiguous(v, "INTERCEPT")

	# Mission bookkeeping — the step-16 seam.
	eq("…_intercept_initial records the probe count", int(v._intercept_initial), 5)
	eq("…_intercept_escaped starts at zero", int(v._intercept_escaped), 0)
	eq("…_intercept_outcome_tier starts unresolved", int(v._intercept_outcome_tier), -1)
	eq("…_primary_id is the first probe", int(v._primary_id), ID0)

	var waypoint_y: float = 0.0
	var all_probe: bool = true
	for u in v._units.values():
		if String(u.ai_state) != "probe" or bool(u.is_aggressive):
			all_probe = false
		if absf(u.destination.x - 200.0) > 0.001:
			all_probe = false
		waypoint_y = u.destination.y
	ok("…every probe is ai_state 'probe', non-aggressive, bound for x=200",
		all_probe)
	ok("…with a waypoint y inside the arena",
		waypoint_y >= 200.0 and waypoint_y <= TV.WORLD_H - 200.0)
	var lead = _unit_at(v, 0)
	ok("…and the lead probe spawns already facing its waypoint",
		absf(_ang_diff(lead.facing,
			(lead.destination - lead.position).angle())) < 0.001)

	# Border sector: either none exists or it is a FRIENDLY neighbour of the
	# target. Asserted as the invariant rather than by re-deriving the pick.
	var bidx: int = int(v._intercept_border_sector)
	if bidx >= 0:
		var target: SectorData = WarStateManager.sectors[m.target_sector_idx]
		ok("…the border sector is adjacent to the target",
			target.adjacent_indices.has(bidx))
		eq("…and friendly-controlled",
			(WarStateManager.sectors[bidx] as SectorData).control,
			SectorData.SectorControl.FRIENDLY)

	# Wave stagger — 2 waves at <= 4 probes, 3 above. Each wave sits 2500 px
	# deeper, so the band index is recoverable exactly (jitter is only -200..0).
	var bands: Array = []
	for u in v._units.values():
		bands.append(int((TV.WORLD_W - 570.0 - u.position.x) / 2500.0))
	eq("…5 probes stagger into 3 waves, round-robin in spawn order",
		str(bands), str([0, 1, 2, 0, 1]))

	_blank(v)
	v._spawn_intercept({"frigates": 4})
	var bands4: Array = []
	for u in v._units.values():
		bands4.append(int((TV.WORLD_W - 570.0 - u.position.x) / 2500.0))
	eq("…4 or fewer probes stagger into only 2", str(bands4), str([0, 1, 0, 1]))

	# Probe count is floored at 3 even for a 1-frigate sector.
	_blank(v)
	v._spawn_intercept({"frigates": 1})
	eq("the probe count is floored at 3", v._units.size(), 3)
	eq("…and _intercept_initial follows the floor", int(v._intercept_initial), 3)

	# An empty fleet dict still floors to 3 — the `_primary_id == -1` fallback
	# branch at the end of the builder is therefore unreachable from a fleet
	# dict alone. Pinned so step 16 cannot "simplify" the floor away.
	_blank(v)
	v._spawn_intercept({})
	eq("an empty fleet dict still fields the 3-probe floor", v._units.size(), 3)

	_reproducible(v, "INTERCEPT", func() -> void: v._spawn_intercept(fleet))


# ---------------------------------------------------------------------------
# 2. SWEEP
# ---------------------------------------------------------------------------

# Replays SWEEP's documented ambush gate: a RandomNumberGenerator seeded from
# mix([_sector_seed(), _SALT_SWEEP_AMBUSH]), one randf, < 0.5. Reading the key
# chain back is the only way to assert WHICH branch the builder should have
# taken for this sector.
func _sweep_rolls_ambush(v: Node) -> bool:
	var r := RandomNumberGenerator.new()
	r.seed = SimRand.mix([v._sector_seed(), TV._SALT_SWEEP_AMBUSH])
	return r.randf() < 0.5


func _test_spawn_sweep_open(v: Node) -> void:
	var fleet := {"destroyers": 3, "frigates": 4}
	_arm(v, MissionData.MissionType.SWEEP, fleet)
	# No hazards at all → `_pick_approach_nebula` returns {} and the open-field
	# branch runs regardless of how the ambush roll landed.
	v._spawn_sweep(fleet)

	eq("SWEEP with no nebula spawns the pack plus its outriders",
		v._units.size(), 7)
	eq("…3 destroyers", _count(v, 1, "destroyer"), 3)
	eq("…4 frigate outriders", _count(v, 1, "frigate"), 4)
	_ids_contiguous(v, "SWEEP (open)")
	eq("…primary is the first destroyer", int(v._primary_id), ID0)
	ok("…and the first destroyer carries the ring",
		bool(_unit_at(v, 0).is_primary_target))

	var open_ok: bool = true
	for u in _typed(v, 1, "destroyer"):
		if String(u.ai_state) != "advance" or not bool(u.is_aggressive):
			open_ok = false
		# Pack anchored at 0.52·W ± 250 px jitter (docs/mission-types.md #6).
		if absf(u.position.x - TV.WORLD_W * 0.52) > 251.0:
			open_ok = false
	ok("…every destroyer advances aggressively from the 0.52·W pack anchor",
		open_ok)

	var frig_ok: bool = true
	for u in _typed(v, 1, "frigate"):
		if not bool(u.is_aggressive):
			frig_ok = false
		if absf(u.position.x - TV.WORLD_W * 0.52) > 301.0:
			frig_ok = false
	ok("…and the outriders hold the pack line when there is no cloud", frig_ok)

	# Destroyer count is floored at 2.
	_blank(v)
	v._spawn_sweep({"destroyers": 0, "frigates": 0})
	eq("the destroyer screen is floored at 2", v._units.size(), 2)
	eq("…both destroyers", _count(v, 1, "destroyer"), 2)

	_reproducible(v, "SWEEP (open)", func() -> void: v._spawn_sweep(fleet))


func _test_spawn_sweep_ambush(v: Node) -> void:
	var fleet := {"destroyers": 2, "frigates": 2}
	# Walk sectors until one rolls the ambush variant, so BOTH branches are
	# exercised with a nebula present rather than only whichever SECT gives.
	var ambush_sector: int = -1
	var open_sector: int = -1
	for i in SECTORS:
		_arm(v, MissionData.MissionType.SWEEP, fleet, {}, 0, false, i)
		if _sweep_rolls_ambush(v):
			if ambush_sector < 0:
				ambush_sector = i
		elif open_sector < 0:
			open_sector = i
		if ambush_sector >= 0 and open_sector >= 0:
			break

	ok("some sector rolls the SWEEP ambush variant", ambush_sector >= 0)
	ok("some sector rolls the open-field variant", open_sector >= 0)

	if ambush_sector >= 0:
		_arm(v, MissionData.MissionType.SWEEP, fleet, {}, 0, false,
			ambush_sector)
		# One on-band cloud (within 0.18·H of the centre y) plus one off-band
		# decoy that `_pick_approach_nebula` must reject.
		var nc := Vector2(TV.WORLD_W * 0.45, TV.WORLD_H * 0.5)
		v._hazards = [
			_nebula(Vector2(TV.WORLD_W * 0.45, TV.WORLD_H * 0.05), 600.0),
			_nebula(nc, 900.0),
		]
		v._spawn_sweep(fleet)

		eq("SWEEP (ambush) still spawns pack + outriders", v._units.size(), 4)
		var amb_ok: bool = true
		for u in _typed(v, 1, "destroyer"):
			if String(u.ai_state) != "ambush" or not bool(u.is_aggressive):
				amb_ok = false
			if u.patrol_center != nc:
				amb_ok = false
			# Orbit radius clampf(nr * 0.55, 320, 700) → 900*0.55 = 495.
			if absf(u.patrol_radius - 495.0) > 0.01:
				amb_ok = false
			if u.position.distance_to(nc) > 900.0:
				amb_ok = false
		ok("…destroyers hide INSIDE the on-band cloud, ai_state 'ambush', "
			+ "orbiting clampf(nr*0.55, 320, 700)", amb_ok)
		ok("…the off-band cloud was rejected by the y-band guard",
			_typed(v, 1, "destroyer")[0].patrol_center == nc)

		var tell_ok: bool = true
		for u in _typed(v, 1, "frigate"):
			if absf(u.position.x - nc.x) > 301.0:
				tell_ok = false
		ok("…and the frigate outriders re-anchor on the cloud as the tell",
			tell_ok)
		eq("…the acquisition floor is still 600 px", TV.SWEEP_AMBUSH_ACQUIRE, 600.0)

		_reproducible(v, "SWEEP (ambush)", func() -> void:
			v._hazards = [_nebula(nc, 900.0)]
			v._spawn_sweep(fleet))

	if open_sector >= 0:
		_arm(v, MissionData.MissionType.SWEEP, fleet, {}, 0, false, open_sector)
		v._hazards = [_nebula(Vector2(TV.WORLD_W * 0.45, TV.WORLD_H * 0.5), 900.0)]
		v._spawn_sweep(fleet)
		var open_ok: bool = true
		for u in _typed(v, 1, "destroyer"):
			if String(u.ai_state) != "advance":
				open_ok = false
		ok("a sector whose roll misses keeps the open pack even with a cloud "
			+ "on the approach band", open_ok)


# ---------------------------------------------------------------------------
# 3. DEFEND (standard and critical)
# ---------------------------------------------------------------------------

func _test_spawn_defend_standard(v: Node) -> void:
	# Garrison thinning is roundi(raw * 0.7): 1→1, 2→1, 3→2.
	var ffleet := {"cruisers": 1, "destroyers": 2, "frigates": 3}
	var efleet := {"cruisers": 1, "destroyers": 3, "frigates": 6}
	_arm(v, MissionData.MissionType.DEFEND, efleet, ffleet)
	v._spawn_defend()

	var bastion := Vector2(TV.WORLD_W * TV.DEFEND_BASTION_AX, TV.WORLD_H * 0.5)

	# Station — always the FIRST unit of the block, so its id anchors the rest.
	var st = _unit_at(v, 0)
	eq("DEFEND mints the station first", int(st.id), ID0)
	eq("…and records it in _station_id", int(v._station_id), ID0)
	eq("…team 0", int(st.team), 0)
	eq("…unit_type station", String(st.unit_type), "station")
	ok("…flagged is_station", bool(st.is_station))
	eq("…parked exactly on the bastion anchor", st.position, bastion)
	approx("…immobile", st.speed, 0.0)
	approx("…standard DEFEND leaves the hull pool unscaled", st.hull_damage_mul, 1.0)
	eq("…_defend_bastion_pos reads the live station", v._defend_bastion_pos(),
		bastion)

	# Depots — 2 or 3 on the 1400–1900 px ring.
	var depots: Array = v._depot_ids
	ok("…standard DEFEND rolls 2-3 depots",
		depots.size() >= 2 and depots.size() <= 3)
	eq("…_depot_initial_count matches", int(v._depot_initial_count), depots.size())
	var ring_ok: bool = true
	for did: int in depots:
		var d = v._units[did]
		if String(d.unit_type) != "transport" or not bool(d.is_escort_target):
			ring_ok = false
		if int(d.team) != 0 or d.speed != 0.0:
			ring_ok = false
		var dist: float = d.position.distance_to(bastion)
		if dist < 1400.0 or dist > 1900.0:
			ring_ok = false
	ok("…every depot is a parked team-0 escort target on the 1400-1900 ring",
		ring_ok)
	eq("…depots follow the station in the id block",
		str(depots.slice(0, 2)), str([ID0 + 1, ID0 + 2]))

	# Garrison — thinned to ~70% and staged on the 750–1100 px ring.
	eq("…the garrison thins cruisers 1 → 1", _count(v, 0, "cruiser"), 1)
	eq("…destroyers 2 → 1", _count(v, 0, "destroyer"), 1)
	eq("…frigates 3 → 2", _count(v, 0, "frigate"), 2)
	var gar_ok: bool = true
	for u in _team_of(v, 0):
		if not bool(u.is_npc_capital):
			continue
		var dist: float = u.position.distance_to(bastion)
		if dist < 750.0 or dist > 1100.0:
			gar_ok = false
	ok("…garrison capitals stage on the 750-1100 px ring", gar_ok)
	eq("…and nothing hostile is on the field at t=0", _team_of(v, 1).size(), 0)

	_ids_contiguous(v, "DEFEND (standard)")

	# Wave bookkeeping.
	eq("…standard DEFEND arms 3 waves", v._wave_data.size(), 3)
	ok("…the last wave is the command wave",
		bool((v._wave_data[2] as Dictionary).get("command", false)))
	ok("…earlier waves are not",
		not bool((v._wave_data[0] as Dictionary).get("command", false)))
	eq("…_wave_num starts at 0", int(v._wave_num), 0)
	approx("…the first wave timer is 6 s", v._wave_timer, 6.0)
	eq("…_command_target_id is unassigned until the boss wave spawns",
		int(v._command_target_id), -1)
	eq("…no primary target is set at build time", int(v._primary_id), -1)

	_reproducible(v, "DEFEND (standard)", func() -> void: v._spawn_defend())


func _test_spawn_defend_critical(v: Node) -> void:
	var ffleet := {"cruisers": 1, "destroyers": 2, "frigates": 3}
	var efleet := {"cruisers": 1, "destroyers": 3, "frigates": 6}
	_arm(v, MissionData.MissionType.DEFEND, efleet, ffleet, 0, true)
	v._spawn_defend()

	var st = v._units[int(v._station_id)]
	approx("critical DEFEND scales incoming station damage by 1/1.3",
		st.hull_damage_mul, 1.0 / 1.3)
	approx("…while the hull itself stays capped at 1.0", st.hull, 1.0)
	eq("…the depot ring is fixed at 2", v._depot_ids.size(), 2)
	eq("…the garrison keeps full strength (cruisers)", _count(v, 0, "cruiser"), 1)
	eq("…(destroyers)", _count(v, 0, "destroyer"), 2)
	eq("…(frigates)", _count(v, 0, "frigate"), 3)
	eq("…and 4 waves are armed", v._wave_data.size(), 4)
	ok("…with the boss flag on wave 4",
		bool((v._wave_data[3] as Dictionary).get("command", false)))
	_ids_contiguous(v, "DEFEND (critical)")

	_reproducible(v, "DEFEND (critical)", func() -> void: v._spawn_defend())


func _test_build_defend_waves(v: Node) -> void:
	_arm(v, MissionData.MissionType.DEFEND,
		{"cruisers": 1, "destroyers": 3, "frigates": 6})

	# The rng parameter is named `_rng` and never read. Pinned, because step 16
	# will be tempted to drop the parameter — and dropping it is only safe
	# while this holds.
	var rng := RandomNumberGenerator.new()
	rng.seed = 42
	var before: int = rng.state
	var waves: Array = v._build_defend_waves(rng, false)
	eq("_build_defend_waves takes NO draw off the rng", rng.state, before)

	eq("…standard DEFEND is 3 waves", waves.size(), 3)
	eq("…frigates split 2/2/2 from a 6-frigate snapshot",
		str([int(waves[0]["frigates"]), int(waves[1]["frigates"]),
			int(waves[2]["frigates"])]), str([2, 2, 2]))
	eq("…destroyers 0/1/2 from a 3-destroyer snapshot",
		str([int(waves[0]["destroyers"]), int(waves[1]["destroyers"]),
			int(waves[2]["destroyers"])]), str([0, 1, 2]))
	eq("…cruisers all land in the final wave", int(waves[2]["cruisers"]), 1)
	eq("…and nowhere else", int(waves[0]["cruisers"]) + int(waves[1]["cruisers"]), 0)

	# Floors: an empty snapshot still fields 4 frigates, 2 destroyers and a
	# guaranteed command cruiser ("sector intel guessed wrong").
	_arm(v, MissionData.MissionType.DEFEND, {})
	var bare: Array = v._build_defend_waves(rng, false)
	eq("an empty snapshot still fields 4 frigates",
		int(bare[0]["frigates"]) + int(bare[1]["frigates"])
			+ int(bare[2]["frigates"]), 4)
	eq("…2 destroyers",
		int(bare[1]["destroyers"]) + int(bare[2]["destroyers"]), 2)
	eq("…and a guaranteed boss cruiser", int(bare[2]["cruisers"]), 1)

	var crit: Array = v._build_defend_waves(rng, true)
	eq("critical DEFEND is 4 waves", crit.size(), 4)
	eq("…frigates split 1/1/1/1 off the floor",
		str([int(crit[0]["frigates"]), int(crit[1]["frigates"]),
			int(crit[2]["frigates"]), int(crit[3]["frigates"])]),
		str([1, 1, 1, 1]))
	eq("…destroyers 0/0/1/1", str([int(crit[0]["destroyers"]),
		int(crit[1]["destroyers"]), int(crit[2]["destroyers"]),
		int(crit[3]["destroyers"])]), str([0, 0, 1, 1]))
	eq("…and the boss wave carries the command cruiser plus one extra",
		int(crit[3]["cruisers"]), 2)

	# SUSPECT (pinned as observed, not blessed): every per-wave share is
	# `maxi(total / N, 1)`, so a snapshot smaller than the wave count inflates
	# the spawned total above the snapshot. With 5 critical frigates the four
	# waves field 1+1+1+2 = 5 (fine), but the floors mean a 4-wave split can
	# never field fewer than 4 frigates and 2 destroyers no matter how thin the
	# sector is. That is the floor doing its job; flagged only because step 16
	# must not "tidy" the maxi() calls into a plain division.
	_arm(v, MissionData.MissionType.DEFEND, {"frigates": 5, "destroyers": 2})
	var c5: Array = v._build_defend_waves(rng, true)
	eq("a 5-frigate critical snapshot distributes exactly 5",
		int(c5[0]["frigates"]) + int(c5[1]["frigates"])
			+ int(c5[2]["frigates"]) + int(c5[3]["frigates"]), 5)


# ---------------------------------------------------------------------------
# 4. RECON
# ---------------------------------------------------------------------------

func _test_spawn_recon(v: Node) -> void:
	var fleet := {"frigates": 2, "destroyers": 1}
	_arm(v, MissionData.MissionType.RECON, fleet)
	v._spawn_recon(fleet)

	var center := Vector2(TV.WORLD_W * 0.32, TV.WORLD_H * 0.5)

	eq("RECON lays exactly 3 scan nodes", v._scan_nodes.size(), 3)
	var node_ok: bool = true
	var revealed: int = 0
	for i in 3:
		var n: Dictionary = v._scan_nodes[i]
		if absf(float(n["radius"]) - TV.SCAN_NODE_RADIUS) > 0.001:
			node_ok = false
		if float(n["progress"]) != 0.0 or bool(n["done"]):
			node_ok = false
		# Ring radius 2400 about the 0.32·W cluster centre; the clamp box
		# (1130..W-1700, 1130..H-1130) does not bite at this centre.
		if absf((n["center"] as Vector2).distance_to(center) - 2400.0) > 1.0:
			node_ok = false
		if bool(n["revealed"]):
			revealed += 1
	ok("…each node is an untouched 200 px disc on the 2400 px ring", node_ok)
	eq("…exactly one node starts revealed", revealed, 1)

	# Equilateral triangle: the three nodes are 120° apart about the centre.
	var a0: float = ((v._scan_nodes[0]["center"] as Vector2) - center).angle()
	var a1: float = ((v._scan_nodes[1]["center"] as Vector2) - center).angle()
	var a2: float = ((v._scan_nodes[2]["center"] as Vector2) - center).angle()
	approx("…node 1 sits 120° off node 0",
		absf(_ang_diff(a0, a1)), TAU / 3.0, 0.001)
	approx("…node 2 sits 120° off node 1",
		absf(_ang_diff(a1, a2)), TAU / 3.0, 0.001)

	# Hunters: frigates ×1.4 floored at 2 → roundi(2 * 1.4) = 3; destroyers
	# ×1.4 → roundi(1 * 1.4) = 1.
	eq("…hunter frigates scale ×1.4", _count(v, 1, "frigate"), 3)
	eq("…hunter destroyers scale ×1.4 with no floor", _count(v, 1, "destroyer"), 1)
	eq("…for 4 hunters total", v._units.size(), 4)
	_ids_contiguous(v, "RECON")
	eq("…RECON sets no primary target", int(v._primary_id), -1)

	var hunt_ok: bool = true
	for u in v._units.values():
		if String(u.ai_state) != "hunt":
			hunt_ok = false
		if u.position.x < center.x - 285.0 or u.position.x > TV.WORLD_W * 0.75:
			hunt_ok = false
		if absf(u.position.y - center.y) > TV.WORLD_H * 0.25 + 1.0:
			hunt_ok = false
		var t: float = float(u.search_repath_timer)
		if t < 0.0 or t > 4.0:
			hunt_ok = false
	ok("…every hunter is ai_state 'hunt', in the deep-side arc, "
		+ "phase-staggered 0-4 s", hunt_ok)
	var stealth_ok: bool = true
	for u in _typed(v, 1, "frigate"):
		if not bool(u.is_stealth):
			stealth_ok = false
	ok("…hunter frigates are stealthed", stealth_ok)
	var ds: Array = _typed(v, 1, "destroyer")
	ok("…hunter destroyers are not", not bool(ds[0].is_stealth))

	# The seeded reveal: nearest node to the mission owner's carrier.
	_blank(v)
	var carrier = TV.TUnit.new()
	carrier.id = 1
	carrier.team = 0
	carrier.is_carrier = true
	carrier.unit_type = "carrier"
	carrier.position = Vector2(1415.0, 600.0)
	carrier.hull = 1.0
	v._units[carrier.id] = carrier
	v._carrier_id = carrier.id
	v._next_id = ID0
	v._spawn_recon(fleet)
	var best_i: int = 0
	var best_d: float = INF
	for i in v._scan_nodes.size():
		var d: float = carrier.position.distance_squared_to(
			v._scan_nodes[i]["center"] as Vector2)
		if d < best_d:
			best_d = d
			best_i = i
	var reveal_ok: bool = true
	for i in v._scan_nodes.size():
		if bool(v._scan_nodes[i]["revealed"]) != (i == best_i):
			reveal_ok = false
	ok("…the revealed node is the one nearest the mission owner's carrier",
		reveal_ok)

	# SUSPECT (pinned as observed, not blessed): `_spawn_recon` APPENDS to
	# `_scan_nodes` without clearing it first — unlike every sibling builder,
	# which clears its own bookkeeping (`_depot_ids.clear()`,
	# `_logistic_transport_ids.clear()`, `_resupply_transport_ids.clear()`).
	# Today it is harmless because `_unload_sector` clears the list before
	# `_spawn_sector_contents` runs, but it makes the builder non-idempotent,
	# and step 16's MissionState bundle must preserve that external clear or a
	# re-entered RECON sector grows a 6-node triangle.
	v._spawn_recon(fleet)
	eq("SUSPECT: a second _spawn_recon ACCUMULATES scan nodes (no self-clear)",
		v._scan_nodes.size(), 6)

	_reproducible(v, "RECON", func() -> void: v._spawn_recon(fleet))


# ---------------------------------------------------------------------------
# 5. BATTLE — three archetypes.
# ---------------------------------------------------------------------------

func _test_spawn_battle_mixed(v: Node) -> void:
	var efleet := {"cruisers": 2, "destroyers": 2, "frigates": 2}
	var ffleet := {"cruisers": 1, "destroyers": 1, "frigates": 1}
	_arm(v, MissionData.MissionType.BATTLE, efleet, ffleet,
		TV.BATTLE_MIXED_SCRAP)
	v._spawn_battle()

	eq("BATTLE/MIXED_SCRAP fields both lines", v._units.size(), 9)
	eq("…6 enemy capitals", _team_of(v, 1).size(), 6)
	eq("…3 friendly NPC capitals", _team_of(v, 0).size(), 3)
	_ids_contiguous(v, "BATTLE (mixed)")

	# The ENEMY line is laid FIRST, heaviest class first — this ordering is
	# what `_next_id` and therefore the state hash depend on.
	eq("…the enemy line is minted before the friendly line",
		str([int(_unit_at(v, 0).team), int(_unit_at(v, 5).team),
			int(_unit_at(v, 6).team)]), str([1, 1, 0]))
	eq("…heaviest enemy class first", String(_unit_at(v, 0).unit_type), "cruiser")
	eq("…then destroyers", String(_unit_at(v, 2).unit_type), "destroyer")
	eq("…then frigates", String(_unit_at(v, 4).unit_type), "frigate")
	eq("…primary is the first enemy capital", int(v._primary_id), ID0)

	# Anchors: enemy ex = 5200, friendly fx = 2400 (Hybrid pull-left).
	var anchors_ok: bool = true
	for u in _typed(v, 1, "cruiser"):
		if absf(u.position.x - 5200.0) > 61.0:
			anchors_ok = false
	for u in _typed(v, 1, "destroyer"):
		if absf(u.position.x - (5200.0 - 300.0)) > 61.0:
			anchors_ok = false
	for u in _typed(v, 1, "frigate"):
		if absf(u.position.x - (5200.0 - 550.0)) > 61.0:
			anchors_ok = false
	ok("…enemy column anchors at ex / ex-300 / ex-550", anchors_ok)
	var f_ok: bool = true
	for u in _typed(v, 0, "cruiser"):
		if absf(u.position.x - 2400.0) > 61.0:
			f_ok = false
	for u in _typed(v, 0, "destroyer"):
		if absf(u.position.x - (2400.0 + 250.0)) > 61.0:
			f_ok = false
	for u in _typed(v, 0, "frigate"):
		if absf(u.position.x - (2400.0 + 500.0)) > 61.0:
			f_ok = false
	ok("…friendly column mirrors it at fx / fx+250 / fx+500", f_ok)

	var cru: Array = _typed(v, 1, "cruiser")
	ok("…MIXED_SCRAP keeps the legacy 200 px row spread",
		absf(absf(cru[0].position.y - cru[1].position.y) - 200.0) <= 80.0)

	var agg_ok: bool = true
	for u in _team_of(v, 1):
		if String(u.ai_state) != "advance" or not bool(u.is_aggressive):
			agg_ok = false
	ok("…every enemy closes the gap aggressively", agg_ok)

	_reproducible(v, "BATTLE (mixed)", func() -> void: v._spawn_battle())


func _test_spawn_battle_cruiser_line(v: Node) -> void:
	var efleet := {"cruisers": 2, "destroyers": 1, "frigates": 2}
	var ffleet := {"cruisers": 2, "frigates": 2}
	_arm(v, MissionData.MissionType.BATTLE, efleet, ffleet,
		TV.BATTLE_CRUISER_LINE)
	v._spawn_battle()

	var line_ok: bool = true
	for u in _typed(v, 1, "cruiser"):
		if absf(u.position.x - 5200.0) > 61.0:
			line_ok = false
	for u in _typed(v, 1, "destroyer"):
		if absf(u.position.x - (5200.0 - 200.0)) > 61.0:
			line_ok = false
	for u in _typed(v, 1, "frigate"):
		if absf(u.position.x - (5200.0 - 400.0)) > 61.0:
			line_ok = false
	ok("BATTLE/CRUISER_LINE pulls destroyers to ex-200 and frigates to ex-400 "
		+ "as outriders", line_ok)

	var cru: Array = _typed(v, 1, "cruiser")
	ok("…capitals stack abreast on the widened 360 px perpendicular spread",
		absf(absf(cru[0].position.y - cru[1].position.y) - 360.0) <= 80.0)
	var frg: Array = _typed(v, 1, "frigate")
	ok("…and the frigate outriders spread 420 px",
		absf(absf(frg[0].position.y - frg[1].position.y) - 420.0) <= 80.0)

	var ffr: Array = _typed(v, 0, "frigate")
	ok("…the friendly outriders push 400 px FORWARD instead",
		absf(ffr[0].position.x - (2400.0 + 400.0)) <= 61.0)


func _test_spawn_battle_carrier_duel(v: Node) -> void:
	var efleet := {"carriers": 1, "cruisers": 1}
	_arm(v, MissionData.MissionType.BATTLE, efleet, {}, TV.BATTLE_CARRIER_DUEL)
	v._spawn_battle()

	var carriers: Array = _typed(v, 1, "carrier")
	eq("BATTLE/CARRIER_DUEL fields the enemy carrier", carriers.size(), 1)
	eq("…the carrier is minted first (heaviest class first)",
		int(carriers[0].id), ID0)
	eq("…and holds the primary-target slot", int(v._primary_id), int(carriers[0].id))
	ok("…flagged on the unit", bool(carriers[0].is_primary_target))
	ok("…the enemy carrier anchors 150 px ahead of the widened ex = 6500",
		absf(carriers[0].position.x - (6500.0 + 150.0)) <= 61.0)
	var wings: int = _wing_count(v)
	ok("…carrying a hangar of whole 5-craft wings", wings > 0 and wings % 5 == 0)
	_ids_contiguous(v, "BATTLE (carrier duel)")

	# SUSPECT (pinned as observed, not blessed): `_force_launch_enemy_hangar`
	# gates on `u.dock_timer <= 0.0`, but `_spawn_enemy_hangar` staggers the
	# roster with `leader.dock_timer = float(slot) * 0.4`. Only slot 0 has a
	# zero timer, so the "force every docked wing into the air at t=0" promise
	# in docs/mission-types.md #4 and in the function's own comment launches
	# exactly ONE of the carrier's four wings. The other 15 craft stay docked
	# and come out on the normal cadence.
	eq("SUSPECT: force-launch releases only the slot-0 wing (dock_timer gate)",
		_docked_count(v), wings - 5)

	# Control: without the archetype, nothing launches at all.
	_arm(v, MissionData.MissionType.BATTLE, efleet, {}, TV.BATTLE_MIXED_SCRAP)
	v._spawn_battle()
	eq("…MIXED_SCRAP leaves the whole hangar docked",
		_docked_count(v), _wing_count(v))
	eq("…and the default pick still lands on the carrier (heaviest first)",
		int(v._primary_id), ID0)


func _test_spawn_battle_primary_fallback(v: Node) -> void:
	# Both snapshots empty → the layout mints nothing and the guaranteed-primary
	# fallback fires: one cruiser exactly on the anchor, no jitter.
	_arm(v, MissionData.MissionType.BATTLE, {}, {}, TV.BATTLE_MIXED_SCRAP)
	v._spawn_battle()
	eq("BATTLE with empty snapshots still guarantees a primary",
		v._units.size(), 1)
	var u = _unit_at(v, 0)
	eq("…a cruiser", String(u.unit_type), "cruiser")
	eq("…parked exactly on the un-jittered enemy anchor",
		u.position, Vector2(5200.0, TV.WORLD_H * 0.5))
	eq("…advancing", String(u.ai_state), "advance")
	eq("…and holding _primary_id", int(v._primary_id), int(u.id))


# ---------------------------------------------------------------------------
# 6. RELIEVE
# ---------------------------------------------------------------------------

func _test_spawn_relieve(v: Node) -> void:
	var ffleet := {"cruisers": 2, "destroyers": 2}
	var efleet := {"cruisers": 1, "frigates": 2}
	_arm(v, MissionData.MissionType.RELIEVE, efleet, ffleet)
	v._spawn_relieve()

	var fx: float = 1415.0 + TV.RELIEVE_ALLY_STANDOFF
	eq("RELIEVE fields both lines", v._units.size(), 7)
	eq("…4 allies", _team_of(v, 0).size(), 4)
	eq("…3 enemies", _team_of(v, 1).size(), 3)
	_ids_contiguous(v, "RELIEVE")
	eq("…the ALLY line is minted first", int(_unit_at(v, 0).team), 0)
	eq("…heaviest ally class first", String(_unit_at(v, 0).unit_type), "cruiser")
	eq("…primary is the first enemy capital", int(v._primary_id), ID0 + 4)

	var ally_ok: bool = true
	for u in _typed(v, 0, "cruiser"):
		if absf(u.position.x - fx) > 61.0:
			ally_ok = false
	for u in _typed(v, 0, "destroyer"):
		if absf(u.position.x - (fx + 200.0)) > 61.0:
			ally_ok = false
	ok("…the ally line anchors at 1415 + RELIEVE_ALLY_STANDOFF", ally_ok)
	var enemy_ok: bool = true
	for u in _typed(v, 1, "cruiser"):
		if absf(u.position.x - (fx + 700.0)) > 61.0:
			enemy_ok = false
	ok("…the enemy line sits 700 px deeper, already in contact", enemy_ok)

	# SUSPECT (pinned as observed, not blessed): both of RELIEVE's layout
	# tables carry a 4th "row spread" column (120 / 150 / 180 / 240 / 320), but
	# neither loop reads `entry[3]` — both multiply by a hard-coded 200.0. The
	# column is dead data. `_lay_fleet_line` (which every other builder uses)
	# DOES honour its 4th column, so a step-16 move that "unifies" RELIEVE onto
	# `_lay_fleet_line` would silently change this formation.
	var cru: Array = _typed(v, 0, "cruiser")
	ok("SUSPECT: RELIEVE rows spread 200 px, ignoring the table's 180 px column",
		absf(absf(cru[0].position.y - cru[1].position.y) - 200.0) <= 80.0)

	# Wounded-start triage.
	var critical: Array = []
	var triage_ok: bool = true
	for u in _team_of(v, 0):
		if bool(u.is_critical_ally):
			critical.append(u)
		elif float(u.hull) < 0.4 or float(u.hull) > 0.85:
			triage_ok = false
	eq("…exactly one critical ally", critical.size(), 1)
	approx("…spawned at 25% hull", critical[0].hull, 0.25)
	eq("…and it is the highest-class hull present",
		String(critical[0].unit_type), "cruiser")
	ok("…every other ally spawns bloodied at 40-85%", triage_ok)
	eq("…ties break first-spawned-wins", int(critical[0].id), ID0)

	# Rank ladder: with a carrier present the carrier takes the critical slot.
	_arm(v, MissionData.MissionType.RELIEVE, efleet,
		{"carriers": 1, "cruisers": 1})
	v._spawn_relieve()
	for u in _team_of(v, 0):
		if bool(u.is_critical_ally):
			eq("…a carrier outranks a cruiser for the critical slot",
				String(u.unit_type), "carrier")

	# Guaranteed primary when the enemy snapshot is empty but non-default.
	_arm(v, MissionData.MissionType.RELIEVE, {"frigates": 0}, ffleet)
	v._spawn_relieve()
	var fallback = v._units[int(v._primary_id)]
	eq("RELIEVE guarantees a primary cruiser when the enemy snapshot is empty",
		String(fallback.unit_type), "cruiser")
	eq("…parked exactly on the un-jittered enemy anchor",
		fallback.position, Vector2(fx + 700.0, TV.WORLD_H * 0.5))

	# Re-arm the baseline configuration: the two sub-tests above swapped the
	# armed MissionData out from under the view.
	_arm(v, MissionData.MissionType.RELIEVE, efleet, ffleet)
	_reproducible(v, "RELIEVE", func() -> void: v._spawn_relieve())


# ---------------------------------------------------------------------------
# 7. ESCORT (non-resupply)
# ---------------------------------------------------------------------------

func _test_spawn_escort(v: Node) -> void:
	_arm(v, MissionData.MissionType.ESCORT)
	# Replay the documented SimRandom key for the interceptor count BEFORE the
	# build, so the expected total is derived from the key chain rather than
	# from the count the builder happened to produce.
	var want_intercept: int = SimRand.randi_range_key(
		SimRand.mix([v._sector_seed(), 17]), 2, 3)
	v._spawn_escort(false)

	eq("ESCORT fields the transport, 2 blockers and the keyed interceptor count",
		v._units.size(), 1 + 2 + want_intercept)
	_ids_contiguous(v, "ESCORT")

	var t = v._units[int(v._escort_id)]
	eq("…the transport is minted first", int(t.id), ID0)
	eq("…team 0", int(t.team), 0)
	eq("…a transport", String(t.unit_type), "transport")
	ok("…flagged is_escort_target", bool(t.is_escort_target))
	approx("…at 130 px/s", t.speed, 130.0)
	approx("…spawning at x = 620", t.position.x, 620.0)
	ok("…within 100 px of the lane centre y",
		absf(t.position.y - TV.WORLD_H * 0.5) <= 100.0)
	eq("…bound for _escort_dest", t.destination, v._escort_dest)
	approx("…which is the shortened RESUPPLY_LANE_END_FRAC lane end",
		v._escort_dest.x, TV.WORLD_W * TV.RESUPPLY_LANE_END_FRAC)
	ok("…with the lane end within 80 px of centre y",
		absf(v._escort_dest.y - TV.WORLD_H * 0.5) <= 80.0)

	eq("…one destroyer blocks the lane", _count(v, 1, "destroyer"), 1)
	eq("…the rest are frigates", _count(v, 1, "frigate"), 1 + want_intercept)
	var block = _unit_at(v, 1)
	eq("…the destroyer is the first blocker", String(block.unit_type), "destroyer")
	ok("…a third of the way down the lane",
		absf(block.position.x - lerpf(t.position.x, v._escort_dest.x, 1.0 / 3.0))
			< 1.0)
	var block2 = _unit_at(v, 2)
	ok("…the frigate blocker two thirds down",
		absf(block2.position.x - lerpf(t.position.x, v._escort_dest.x, 2.0 / 3.0))
			< 1.0)

	var near_dest: bool = true
	for i in range(3, v._units.size()):
		var u = _unit_at(v, i)
		if u.position.x > v._escort_dest.x - 80.0 \
				or u.position.x < v._escort_dest.x - 400.0:
			near_dest = false
	ok("…and the interceptors sit 80-400 px short of the destination", near_dest)

	_reproducible(v, "ESCORT", func() -> void: v._spawn_escort(false))

	# `_spawn_escort(true)` is a pure forwarder to `_spawn_escort_resupply`.
	_arm(v, MissionData.MissionType.ESCORT_RESUPPLY)
	v._spawn_escort(true)
	var forwarded: String = _snap(v)
	_blank(v)
	v._spawn_escort_resupply()
	eq("_spawn_escort(true) forwards verbatim to _spawn_escort_resupply",
		_snap(v), forwarded)


# ---------------------------------------------------------------------------
# 8. ESCORT_RESUPPLY
# ---------------------------------------------------------------------------

func _assert_convoy(v: Node, label: String) -> void:
	eq("%s fields RESUPPLY_CONVOY_SIZE transports" % label,
		v._resupply_transport_ids.size(), TV.RESUPPLY_CONVOY_SIZE)
	eq("%s: the convoy claims the head of the id block" % label,
		str(v._resupply_transport_ids), str([ID0, ID0 + 1, ID0 + 2]))
	eq("%s: _escort_id is the column lead" % label,
		int(v._escort_id), ID0)
	eq("%s: _resupply_delivered starts at zero" % label,
		int(v._resupply_delivered), 0)

	var lead = v._units[ID0]
	var second = v._units[ID0 + 1]
	var third = v._units[ID0 + 2]
	approx("%s: the column pitch is 220 px" % label,
		lead.position.distance_to(second.position), 220.0, 0.01)
	approx("%s: …uniformly" % label,
		second.position.distance_to(third.position), 220.0, 0.01)
	ok("%s: followers trail BEHIND the lead" % label,
		second.position.x < lead.position.x)

	var tr_ok: bool = true
	for tid: int in v._resupply_transport_ids:
		var t = v._units[tid]
		if int(t.team) != 0 or String(t.unit_type) != "transport":
			tr_ok = false
		if not bool(t.is_escort_target) or t.destination != v._escort_dest:
			tr_ok = false
		if absf(float(t.speed) - 130.0) > 0.001:
			tr_ok = false
	ok(("%s: every transport is a team-0 escort target at 130 px/s "
		+ "bound for _escort_dest") % label, tr_ok)
	approx("%s: the lane ends at RESUPPLY_LANE_END_FRAC·W" % label,
		v._escort_dest.x, TV.WORLD_W * TV.RESUPPLY_LANE_END_FRAC)
	eq("%s: exactly one destroyer anchors the gauntlet" % label,
		_count(v, 1, "destroyer"), 1)
	_ids_contiguous(v, label)


# Count the frigates whose detect_range was halved — the only observable tell
# that distinguishes a nebula ambusher from an ordinary blocker (both end up in
# the default "patrol" ai_state).
func _ambusher_ids(v: Node) -> Array:
	var stock: float = 0.0
	var seen: Array = _typed(v, 1, "frigate")
	for u in seen:
		stock = maxf(stock, float(u.detect_range))
	var out: Array = []
	for u in seen:
		if float(u.detect_range) < stock - 0.001:
			out.append(int(u.id))
	return out


func _nebula_ambushers(v: Node) -> int:
	return _ambusher_ids(v).size()


func _test_spawn_escort_resupply_fallback(v: Node) -> void:
	_arm(v, MissionData.MissionType.ESCORT_RESUPPLY)
	v._hazards = []   # no nebulas → the legacy static block layout
	v._spawn_escort_resupply()

	_assert_convoy(v, "ESCORT_RESUPPLY (no nebula)")
	eq("…no nebula ambushers without a cloud", _nebula_ambushers(v), 0)
	# 3 transports + (1 destroyer + 2 frigates) static block + 2-3 interceptors.
	ok("…the fallback block fields 2-3 destination interceptors",
		v._units.size() >= 8 and v._units.size() <= 9)
	eq("…the static blockers are destroyer, frigate, frigate in that order",
		str([String(_unit_at(v, 3).unit_type), String(_unit_at(v, 4).unit_type),
			String(_unit_at(v, 5).unit_type)]),
		str(["destroyer", "frigate", "frigate"]))

	var lane_ok: bool = true
	for i in range(3, 6):
		var u = _unit_at(v, i)
		if u.position.x < v._units[ID0].position.x \
				or u.position.x > v._escort_dest.x:
			lane_ok = false
	ok("…and they sit on the lane between start and destination", lane_ok)

	_reproducible(v, "ESCORT_RESUPPLY (no nebula)", func() -> void:
		v._hazards = []
		v._spawn_escort_resupply())


func _test_spawn_escort_resupply_nebula(v: Node) -> void:
	_arm(v, MissionData.MissionType.ESCORT_RESUPPLY)
	# Four clouds straddling the lane (620 → 0.42·W at centre y), so the
	# per-cloud 50% roll is very likely to fire and the cap is exercised.
	var lane_y: float = TV.WORLD_H * 0.5
	v._hazards = [
		_nebula(Vector2(2200.0, lane_y), 500.0),
		_nebula(Vector2(4000.0, lane_y), 500.0),
		_nebula(Vector2(5800.0, lane_y), 500.0),
		_nebula(Vector2(7400.0, lane_y), 500.0),
		# Far off the lane — must be rejected by the nr + 400 band guard.
		_nebula(Vector2(16000.0, 1200.0), 500.0),
	]
	v._spawn_escort_resupply()

	_assert_convoy(v, "ESCORT_RESUPPLY (nebula)")
	var ambushers: int = _nebula_ambushers(v)
	ok("…nebula ambushers are capped at 2", ambushers <= 2)

	if ambushers > 0:
		var amb_ok: bool = true
		for aid: int in _ambusher_ids(v):
			var u = v._units[aid]
			if String(u.ai_state) != "patrol":
				amb_ok = false
			if u.patrol_center != u.position:
				amb_ok = false
			if u.position.x > 9000.0:
				amb_ok = false   # an off-lane cloud was used
		ok("…each ambusher lurks in 'patrol' anchored where it spawned, "
			+ "inside a LANE cloud", amb_ok)
		ok("…the ambushers are minted directly after the convoy",
			int(_ambusher_ids(v)[0]) == ID0 + 3)
		# Staged beats: 2 frigates at t≈0.30, 1 destroyer at t≈0.55, 2-3
		# frigates at t≈0.85.
		var expected_min: int = 3 + ambushers + 2 + 1 + 2
		var expected_max: int = 3 + ambushers + 2 + 1 + 3
		ok("…the three staged pressure beats replace the static block",
			v._units.size() >= expected_min and v._units.size() <= expected_max)
		var start_pos: Vector2 = v._units[ID0].position
		var beat1 = _unit_at(v, 3 + ambushers)
		ok("…beat 1 lands near t=0.30 of the lane",
			beat1.position.distance_to(
				start_pos.lerp(v._escort_dest, 0.30)) < 400.0)
		var beat2 = _unit_at(v, 3 + ambushers + 2)
		eq("…beat 2 is the lone destroyer", String(beat2.unit_type), "destroyer")
		ok("…near t=0.55",
			absf(beat2.position.x
				- start_pos.lerp(v._escort_dest, 0.55).x) < 1.0)

	_reproducible(v, "ESCORT_RESUPPLY (nebula)", func() -> void:
		v._hazards = [
			_nebula(Vector2(2200.0, lane_y), 500.0),
			_nebula(Vector2(4000.0, lane_y), 500.0),
			_nebula(Vector2(5800.0, lane_y), 500.0),
			_nebula(Vector2(7400.0, lane_y), 500.0),
		]
		v._spawn_escort_resupply())


# ---------------------------------------------------------------------------
# 9. LOGISTIC_STRIKE
# ---------------------------------------------------------------------------

func _logistic_variants(v: Node) -> Array:
	var out: Array = []
	for tid: int in v._logistic_transport_ids:
		out.append(String(v._units[tid].variant))
	return out


func _test_spawn_logistic_strike(v: Node) -> void:
	var entry := Vector2(TV.WORLD_W * 0.30, TV.WORLD_H * 0.12)
	var exit_pt := Vector2(TV.WORLD_W * 0.78, TV.WORLD_H * 0.62)

	_arm(v, MissionData.MissionType.LOGISTIC_STRIKE, {}, {}, 0)
	v._spawn_logistic_strike({})

	eq("LOGISTIC_STRIKE fields 3 transports plus 3 escorts", v._units.size(), 6)
	_ids_contiguous(v, "LOGISTIC_STRIKE")
	eq("…the convoy claims the head of the id block",
		str(v._logistic_transport_ids), str([ID0, ID0 + 1, ID0 + 2]))
	eq("…_logistic_escaped starts at zero", int(v._logistic_escaped), 0)
	eq("…the lead transport is the primary marker", int(v._primary_id), ID0)
	ok("…flagged on the unit", bool(v._units[ID0].is_primary_target))

	var lead = v._units[ID0]
	eq("…the lead sits exactly on the lane entry", lead.position, entry)
	eq("…bound for the lane exit", lead.destination, exit_pt)
	approx("…facing down the lane", lead.facing, (exit_pt - entry).angle())
	approx("…the column pitch is 220 px",
		lead.position.distance_to(v._units[ID0 + 1].position), 220.0, 0.01)
	var convoy_ok: bool = true
	for tid: int in v._logistic_transport_ids:
		var t = v._units[tid]
		if int(t.team) != 1 or String(t.unit_type) != "transport":
			convoy_ok = false
		if t.destination != exit_pt or float(t.detect_range) != 0.0:
			convoy_ok = false
	ok("…every transport is a blind team-1 hauler bound for the exit", convoy_ok)

	eq("…archetype 0 is three PLAIN haulers",
		str(_logistic_variants(v)), str(["PLAIN", "PLAIN", "PLAIN"]))
	var plain_ok: bool = true
	for tid: int in v._logistic_transport_ids:
		if absf(float(v._units[tid].speed) - 90.0) > 0.001:
			plain_ok = false
		if bool(v._units[tid].is_decoy):
			plain_ok = false
	ok("…at the 90 px/s base speed, none a decoy", plain_ok)

	eq("…escorted by one destroyer", _count(v, 1, "destroyer"), 1)
	eq("…and two frigates", _count(v, 1, "frigate"), 2)
	var esc_ok: bool = true
	var anchor := entry + (exit_pt - entry) * 0.25
	for i in range(3, 6):
		var u = _unit_at(v, i)
		if String(u.ai_state) != "advance" or not bool(u.is_aggressive):
			esc_ok = false
		if u.position.distance_to(anchor) > 400.0:
			esc_ok = false
	ok("…every escort is aggressive and anchored a quarter down the lane", esc_ok)

	# Archetype 1 — HEAVY / PLAIN / FAST.
	_arm(v, MissionData.MissionType.LOGISTIC_STRIKE, {}, {}, 1)
	v._spawn_logistic_strike({})
	eq("archetype 1 is HEAVY / PLAIN / FAST",
		str(_logistic_variants(v)), str(["HEAVY", "PLAIN", "FAST"]))
	approx("…HEAVY carries double hull", v._units[ID0].hull, 2.0)
	approx("…and initial_hull follows", v._units[ID0].initial_hull, 2.0)
	approx("…HEAVY runs at 0.7× base", v._units[ID0].speed, 63.0)
	approx("…PLAIN at base", v._units[ID0 + 1].speed, 90.0)
	approx("…FAST at 1.4× base", v._units[ID0 + 2].speed, 126.0)

	# Archetype 2 — HEAVY / ARMED / DECOY.
	_arm(v, MissionData.MissionType.LOGISTIC_STRIKE, {}, {}, 2)
	v._spawn_logistic_strike({})
	eq("archetype 2 is HEAVY / ARMED / DECOY",
		str(_logistic_variants(v)), str(["HEAVY", "ARMED", "DECOY"]))
	var armed = v._units[ID0 + 1]
	eq("…ARMED mounts exactly one hardpoint", armed.weapons.size(), 1)
	var w: Dictionary = armed.weapons[0]
	approx("…a rear-arc cannon", float(w["arc_center"]), PI)
	eq("…drawing no carrier ordnance", String(w["ordnance"]), "none")
	approx("…with attack_power above zero so damage rolls register",
		armed.attack_power, 0.5)
	ok("…DECOY is flagged out of the kill tally", bool(v._units[ID0 + 2].is_decoy))
	ok("…and the real haulers are not",
		not bool(v._units[ID0].is_decoy) and not bool(armed.is_decoy))

	# Re-arm archetype 0 — the two blocks above swapped the armed MissionData.
	_arm(v, MissionData.MissionType.LOGISTIC_STRIKE, {}, {}, 0)
	_reproducible(v, "LOGISTIC_STRIKE", func() -> void:
		v._spawn_logistic_strike({}))


# ---------------------------------------------------------------------------
# 10. STRIKE / CARRIER_STRIKE — `_spawn_enemy_fleet` + posture.
# ---------------------------------------------------------------------------

func _test_spawn_enemy_fleet(v: Node) -> void:
	var fleet := {"cruisers": 1, "destroyers": 2, "frigates": 2}

	# CARRIER_STRIKE keeps the deep far-edge anchor.
	_arm(v, MissionData.MissionType.CARRIER_STRIKE, fleet)
	v._spawn_enemy_fleet(fleet)
	eq("CARRIER_STRIKE fields the whole fleet", v._units.size(), 5)
	_ids_contiguous(v, "CARRIER_STRIKE")
	eq("…primary is the first (heaviest) capital", int(v._primary_id), ID0)
	ok("…anchored at the far edge (W - 1700)",
		absf(_typed(v, 1, "cruiser")[0].position.x - (TV.WORLD_W - 1700.0)) <= 61.0)
	var agg: bool = true
	for u in v._units.values():
		if String(u.ai_state) != "advance" or not bool(u.is_aggressive):
			agg = false
	ok("…every ship closes aggressively", agg)
	_reproducible(v, "CARRIER_STRIKE",
		func() -> void: v._spawn_enemy_fleet(fleet))

	# STRIKE ADVANCE / REPAIRING pull the anchor to 0.62·W.
	_arm(v, MissionData.MissionType.STRIKE, fleet, {}, 0)
	v._spawn_enemy_fleet(fleet)
	ok("STRIKE/ADVANCE anchors at 0.62·W",
		absf(_typed(v, 1, "cruiser")[0].position.x - TV.WORLD_W * 0.62) <= 61.0)

	# STRIKE WITHDRAWING starts mid-map.
	_arm(v, MissionData.MissionType.STRIKE, fleet, {}, 2)
	v._spawn_enemy_fleet(fleet)
	ok("STRIKE/WITHDRAWING anchors at 0.50·W",
		absf(_typed(v, 1, "cruiser")[0].position.x - TV.WORLD_W * 0.50) <= 61.0)

	# Guaranteed primary fallback on an empty fleet.
	_arm(v, MissionData.MissionType.CARRIER_STRIKE, {})
	v._spawn_enemy_fleet({})
	eq("an empty enemy fleet still guarantees one primary", v._units.size(), 1)
	eq("…a cruiser on the un-jittered anchor", _unit_at(v, 0).position,
		Vector2(TV.WORLD_W - 1700.0, TV.WORLD_H * 0.5))


func _test_strike_posture(v: Node) -> void:
	var fleet := {"cruisers": 1, "destroyers": 1}

	for arch: int in [0, 1, 2]:
		_arm(v, MissionData.MissionType.STRIKE, fleet, {}, arch)
		v._spawn_enemy_fleet(fleet)
		var p = v._units[int(v._primary_id)]
		eq("STRIKE posture %d is stamped on the primary" % arch,
			int(p.strike_posture), arch)
		approx("…with the far-edge jump-out line", p.strike_jump_out.x,
			TV.WORLD_W - TV.STRIKE_JUMP_OUT_X)
		approx("…on the primary's own lane", p.strike_jump_out.y, p.position.y)
		match arch:
			1:
				approx("…REPAIRING anchors the primary", p.speed, 0.0)
				ok("…arming deferred self-repair", bool(p.strike_repair_armed))
				ok("…and not the runner latch", not bool(p.strike_armed_runner))
			2:
				ok("…WITHDRAWING arms the runner latch",
					bool(p.strike_armed_runner))
				ok("…but does not bolt at spawn", float(p.speed) > 0.0)
			_:
				ok("…ADVANCE arms neither latch",
					not bool(p.strike_repair_armed)
						and not bool(p.strike_armed_runner))

	# CARRIER_STRIKE shares the spawn helper but must NOT take a posture.
	_arm(v, MissionData.MissionType.CARRIER_STRIKE, fleet, {}, 2)
	v._spawn_enemy_fleet(fleet)
	var cp = v._units[int(v._primary_id)]
	ok("CARRIER_STRIKE is unaffected by the posture roll",
		not bool(cp.strike_armed_runner) and int(cp.strike_posture) == 0)


# ---------------------------------------------------------------------------
# 11. Ambient sector garrisons.
# ---------------------------------------------------------------------------

func _test_spawn_sector_fleets(v: Node) -> void:
	var idx: int = 5
	var s: SectorData = WarStateManager.sectors[idx]
	var keep_e: Dictionary = s.enemy_fleet.duplicate()
	var keep_f: Dictionary = s.friendly_fleet.duplicate()
	s.enemy_fleet = {"cruisers": 1, "destroyers": 1, "frigates": 1}
	s.friendly_fleet = {"cruisers": 1, "frigates": 2}

	v._mission = null
	v._current_sector_idx = idx

	_blank(v)
	v._spawn_sector_fleets(idx, TV.AMBIENT_FULL)
	eq("AMBIENT_FULL paints both garrisons", v._units.size(), 6)
	eq("…3 enemy", _team_of(v, 1).size(), 3)
	eq("…3 friendly", _team_of(v, 0).size(), 3)
	eq("…the enemy garrison is minted first", int(_unit_at(v, 0).team), 1)
	_ids_contiguous(v, "AMBIENT_FULL")
	var full_ok: bool = true
	for u in _team_of(v, 1):
		if String(u.ai_state) != "advance" or not bool(u.is_aggressive):
			full_ok = false
		if absf(u.position.x - (TV.WORLD_W - 1700.0)) > 611.0:
			full_ok = false
	ok("…a contested sector's enemy garrison presses from the right anchor",
		full_ok)
	var fr_ok: bool = true
	for u in _team_of(v, 0):
		if String(u.ai_state) != "advance" or not bool(u.is_aggressive):
			fr_ok = false
		if absf(u.position.x - 5380.0) > 561.0:
			fr_ok = false
	ok("…and the allied garrison engages from the 5380 anchor", fr_ok)

	_blank(v)
	v._spawn_sector_fleets(idx, TV.AMBIENT_ENEMY_ONLY)
	eq("AMBIENT_ENEMY_ONLY paints only the enemy garrison", v._units.size(), 3)
	eq("…and nothing friendly", _team_of(v, 0).size(), 0)
	var patrol_ok: bool = true
	for u in _team_of(v, 1):
		if String(u.ai_state) != "patrol" or bool(u.is_aggressive):
			patrol_ok = false
	ok("…an enemy-held sector's garrison holds its default patrol", patrol_ok)

	_blank(v)
	v._spawn_sector_fleets(idx, TV.AMBIENT_FRIENDLY_ONLY)
	eq("AMBIENT_FRIENDLY_ONLY paints only the allied garrison",
		v._units.size(), 3)
	eq("…and nothing hostile", _team_of(v, 1).size(), 0)
	var quiet_ok: bool = true
	for u in _team_of(v, 0):
		if String(u.ai_state) != "patrol" or bool(u.is_aggressive):
			quiet_ok = false
	ok("…a friendly-held sector's garrison is quieted back to patrol "
		+ "(overriding _new_npc_friendly's advance default)", quiet_ok)

	_blank(v)
	v._spawn_sector_fleets(-1, TV.AMBIENT_FULL)
	eq("an out-of-range sector index spawns nothing", v._units.size(), 0)
	eq("…and claims no ids", int(v._next_id), ID0)

	s.enemy_fleet = keep_e
	s.friendly_fleet = keep_f


# ---------------------------------------------------------------------------
# 12. Wave helpers.
# ---------------------------------------------------------------------------

func _test_split_wave(v: Node) -> void:
	var wave := {"frigates": 5, "destroyers": 2, "cruisers": 1, "command": true}
	var h0: Dictionary = v._split_wave(wave, 0)
	var h1: Dictionary = v._split_wave(wave, 1)

	eq("_split_wave half 0 takes the ceiling of every class",
		str([int(h0["frigates"]), int(h0["destroyers"]), int(h0["cruisers"])]),
		str([3, 1, 1]))
	eq("…half 1 takes the remainder",
		str([int(h1["frigates"]), int(h1["destroyers"]), int(h1["cruisers"])]),
		str([2, 1, 0]))
	ok("…and the command flag is dropped from both halves",
		not h0.has("command") and not h1.has("command"))
	eq("…the halves conserve the whole",
		int(h0["frigates"]) + int(h1["frigates"]), 5)
	eq("…the source wave is untouched", int(wave["frigates"]), 5)

	var empty: Dictionary = v._split_wave({}, 0)
	eq("…a missing class splits to zero", int(empty["cruisers"]), 0)


func _test_spawn_defend_wave_at(v: Node) -> void:
	_arm(v, MissionData.MissionType.DEFEND, {"frigates": 4})
	var origin := Vector2(8000.0, 7000.0)
	var wave := {"cruisers": 1, "destroyers": 1, "frigates": 2}

	var rng := RandomNumberGenerator.new()
	rng.seed = 0xD1CE
	v._spawn_defend_wave_at(wave, origin, rng, false)

	# Documented per-unit draw sequence: one randf_range for the x jitter, then
	# _new_enemy's patrol_angle randf. Two draws per unit, in class order.
	var ref := RandomNumberGenerator.new()
	ref.seed = 0xD1CE
	for _i in 4:
		ref.randf_range(-60, 60)
		ref.randf()
	eq("_spawn_defend_wave_at consumed exactly 2 draws per unit", rng.state,
		ref.state)

	eq("…spawning the whole wave", v._units.size(), 4)
	eq("…cruisers, then destroyers, then frigates",
		str([String(_unit_at(v, 0).unit_type), String(_unit_at(v, 1).unit_type),
			String(_unit_at(v, 2).unit_type)]),
		str(["cruiser", "destroyer", "frigate"]))
	_ids_contiguous(v, "_spawn_defend_wave_at")
	var at_origin: bool = true
	for u in v._units.values():
		if absf(u.position.x - origin.x) > 61.0:
			at_origin = false
	ok("…all at the origin ± the 60 px x jitter", at_origin)
	var frg: Array = _typed(v, 1, "frigate")
	approx("…with a 150 px perpendicular row spread",
		absf(frg[0].position.y - frg[1].position.y), 150.0, 0.01)
	eq("…and 4 jump-in flashes", v._jump_flashes.size(), 4)

	var no_station: bool = true
	for u in v._units.values():
		if String(u.ai_state) == "pursue":
			no_station = false
	ok("…with no station on the field the wave keeps _new_enemy's patrol state",
		no_station)
	eq("…and no command target is assigned off a non-boss wave",
		int(v._command_target_id), -1)

	# With a station alive, every wave unit locks onto it.
	_blank(v)
	var st = TV.TUnit.new()
	st.id = 1
	st.team = 0
	st.unit_type = "station"
	st.is_station = true
	st.hull = 1.0
	v._units[st.id] = st
	v._station_id = st.id
	v._next_id = ID0
	var rng2 := RandomNumberGenerator.new()
	rng2.seed = 7
	v._spawn_defend_wave_at(wave, origin, rng2, true)
	var locked: bool = true
	for u in v._units.values():
		if int(u.team) != 1:
			continue
		if String(u.ai_state) != "pursue" or int(u.target_id) != st.id \
				or not bool(u.is_aggressive):
			locked = false
	ok("…a live station makes the whole wave pursue it", locked)
	eq("…and a boss wave tags its first cruiser as the command target",
		int(v._command_target_id), ID0)
	eq("…which also claims _primary_id", int(v._primary_id), ID0)
	ok("…flagged on the unit", bool(v._units[ID0].is_primary_target))

	# Only ONE command target per wave, even with two cruisers.
	_blank(v)
	v._station_id = -1
	var rng3 := RandomNumberGenerator.new()
	rng3.seed = 7
	v._spawn_defend_wave_at({"cruisers": 2}, origin, rng3, true)
	eq("…only the first cruiser of a boss wave is tagged",
		int(v._command_target_id), ID0)
	ok("…the second is not", not bool(v._units[ID0 + 1].is_primary_target))


func _test_spawn_next_wave_standard(v: Node) -> void:
	_arm(v, MissionData.MissionType.DEFEND, {"frigates": 4})
	# A single-unit wave so the per-unit perpendicular spread is exactly zero
	# and the origin's keyed y jitter is readable straight off the unit.
	v._wave_data = [{"destroyers": 1}]
	v._wave_num = 0
	var bastion: Vector2 = v._defend_bastion_pos()

	# Replay the documented origin key chain.
	var wave_key: int = SimRand.mix([v._sector_seed(), TV._SALT_DEFEND_WAVE, 1])
	var want_y: float = bastion.y + SimRand.randf_range_key(
		SimRand.mix([wave_key, 2]), -TV.WORLD_H * 0.18, TV.WORLD_H * 0.18)

	v._spawn_next_wave()

	eq("_spawn_next_wave advances the wave counter", int(v._wave_num), 1)
	eq("…spawning the wave's composition", v._units.size(), 1)
	var u = _unit_at(v, 0)
	eq("…a destroyer", String(u.unit_type), "destroyer")
	approx("…jumping in at the enemy-side standoff ring",
		u.position.x, bastion.x + TV.DEFEND_WAVE_STANDOFF, 61.0)
	approx("…with the y offset taken from mix([wave_key, 2])",
		u.position.y, want_y, 0.001)
	ok("…and the standoff is bastion-relative, not far-edge",
		u.position.x < TV.WORLD_W - 1700.0)
	eq("…marking all waves spawned once the list is exhausted",
		bool(v._all_waves_spawned), true)

	# The bastion fallback when no station is on the field.
	eq("_defend_bastion_pos falls back to the deterministic anchor",
		bastion, Vector2(TV.WORLD_W * TV.DEFEND_BASTION_AX, TV.WORLD_H * 0.5))


func _test_spawn_next_wave_critical_flank(v: Node) -> void:
	var m := _arm(v, MissionData.MissionType.DEFEND, {"frigates": 4}, {}, 0, true)
	m.is_critical = true
	v._wave_data = [{"frigates": 1}, {"destroyers": 1}, {"frigates": 1},
		{"cruisers": 1, "command": true}]
	v._wave_num = 1   # the next call becomes wave 2 — the opposite-flank push
	var bastion: Vector2 = v._defend_bastion_pos()

	var wave_key: int = SimRand.mix([v._sector_seed(), TV._SALT_DEFEND_WAVE, 2])
	var want_y: float = bastion.y + (-TV.DEFEND_WAVE_STANDOFF
		if SimRand.chance(SimRand.mix([wave_key, 1]), 0.5)
		else TV.DEFEND_WAVE_STANDOFF)

	v._spawn_next_wave()
	eq("critical wave 2 is a single-origin flank push", v._units.size(), 1)
	var u = _unit_at(v, 0)
	approx("…whose y comes off the keyed flank flip, not a bare randi",
		u.position.y, want_y, 0.001)
	approx("…directly above or below the bastion", u.position.x, bastion.x, 61.0)
	ok("…a full DEFEND_WAVE_STANDOFF away",
		absf(u.position.y - bastion.y) > TV.DEFEND_WAVE_STANDOFF - 1.0)


func _test_spawn_next_wave_pincer(v: Node) -> void:
	var m := _arm(v, MissionData.MissionType.DEFEND, {"frigates": 4}, {}, 0, true)
	m.is_critical = true
	v._wave_data = [{"frigates": 1}, {"destroyers": 1},
		{"frigates": 3, "destroyers": 2}, {"cruisers": 1, "command": true}]
	v._wave_num = 2   # the next call becomes wave 3 — the pincer
	var bastion: Vector2 = v._defend_bastion_pos()

	v._spawn_next_wave()
	eq("critical wave 3 splits across both flanks", int(v._wave_num), 3)
	eq("…fielding the whole composition between the two arms",
		v._units.size(), 5)
	_ids_contiguous(v, "DEFEND pincer")

	# Half 0 (ceil) spawns first at the TOP flank, half 1 at the bottom.
	var top: int = 0
	var bottom: int = 0
	for u in v._units.values():
		if u.position.y < bastion.y:
			top += 1
		else:
			bottom += 1
	eq("…the ceiling half (1 destroyer + 2 frigates) goes to the first arm",
		top, 3)
	eq("…and the remainder to the second", bottom, 2)
	var first_three_top: bool = true
	for i in 3:
		if _unit_at(v, i).position.y >= bastion.y:
			first_three_top = false
	ok("…the first arm is minted entirely before the second", first_three_top)
	var on_axis: bool = true
	for u in v._units.values():
		if absf(u.position.x - bastion.x) > 61.0:
			on_axis = false
		if absf(absf(u.position.y - bastion.y) - TV.DEFEND_WAVE_STANDOFF) > 260.0:
			on_axis = false
	ok("…both arms sit on the bastion's vertical axis at the standoff ring",
		on_axis)


func _test_spawn_next_wave_exhaustion(v: Node) -> void:
	_arm(v, MissionData.MissionType.DEFEND, {"frigates": 4})
	v._wave_data = []
	v._wave_num = 0
	v._all_waves_spawned = false
	v._spawn_next_wave()
	eq("an empty wave list spawns nothing", v._units.size(), 0)
	ok("…and latches _all_waves_spawned", bool(v._all_waves_spawned))
	eq("…without advancing the counter", int(v._wave_num), 0)
	eq("…or claiming an id", int(v._next_id), ID0)
