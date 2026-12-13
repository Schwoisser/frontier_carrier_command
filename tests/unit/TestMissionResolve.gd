extends "res://tests/TestBase.gd"

# =============================================================================
#  TestMissionResolve — characterisation of mission bookkeeping DURING a
#  mission: the per-tick tickers, the escape / delivery callbacks, the
#  `_check_mission` outcome ladder, `_on_unit_killed`'s INTERCEPT counter, and
#  the two reset blocks.
#
#  WHY THIS SUITE EXISTS
#  ---------------------
#  `tests/unit/TestMissionSpawn.gd` already gates the ten `_spawn_<type>`
#  BUILDERS — i.e. the mission-bookkeeping cluster as it stands the instant a
#  mission is built. The other half — the 21 of those vars that are MUTATED
#  while the mission runs — had no gate at all, and nothing else can supply
#  one:
#
#    * The golden determinism fixture cannot see any of it.
#      `TestDeterminism._pin_env` sets `GameManager.current_mission = null`, so
#      no recorded scenario ever runs a mission. None of these code paths
#      execute during a replay.
#    * `compute_state_hash` folds exactly ONE var out of this cluster
#      (`_mission_time`). `_wave_num`, `_wave_timer`, `_all_waves_spawned`,
#      every `_scan_nodes` element field, `_scan_done`, `_intercept_escaped`,
#      `_intercept_forward_kills`, `_logistic_escaped`, `_resupply_delivered`,
#      `_encounter_timer`, `_mission_engaged_time`, `_relieve_relief_reached`,
#      `_carrier_strike_reinforce_idx` and `_mission_state` are NOT hashed, so
#      a hash-diff harness stays green while any of them silently changes.
#
#  RefactorPlan Phase 4 step 16 wants to bundle this cluster into a
#  `MissionState` object and then lift the spawners out. This suite is the only
#  thing standing between that move and a silent behaviour change.
#
#  THREE THINGS IT PINS THAT NOTHING ELSE DOES
#  -------------------------------------------
#  1. RESET PARITY (`_test_reset_parity`). `_unload_sector` and
#     `_clear_designated_mission` each contain the SAME 20-assignment objective
#     reset block plus `_carrier_strike_reinforce_idx` / `_primary_id` — 22
#     shared fields — and then deliberately diverge (`_unload_sector` also
#     clears `_jump_points` / `_travel_jps` / `_encounter_timer` /
#     `_inspect_id` / `_resupply_runs`; `_clear_designated_mission` also
#     drops `_mission` / `_mission_owner` / `_mission_state` / `_end_timer` /
#     `_retreated`). A "unification" that silently drops one field from either
#     side, or that accidentally makes the two identical, fails here.
#  2. CONTAINER ALIASING (`_test_container_aliasing`). `_wave_data`,
#     `_depot_ids`, `_scan_nodes`, `_logistic_transport_ids` and
#     `_resupply_transport_ids` are mutated THROUGH the member reference
#     (`.clear()` / `.append()` / `.erase()`, and for `_scan_nodes` by writing
#     into the element dictionaries). If a `MissionState` accessor ever hands
#     back a `.duplicate()`, those mutations become no-ops in the caller. The
#     tests here compare object identity with `is_same()` AND observe the
#     mutation through a reference captured beforehand — for `_scan_nodes`
#     both at the Array level (a shallow duplicate already breaks appends) and
#     at the element-Dictionary level (a shallow duplicate still works, a deep
#     one breaks scanning outright).
#  3. The `_primary_id` / `_escort_id` RE-POINT the three escape / delivery
#     callbacks perform. Nothing else exercises the hand-off loop.
#
#  NOT A MIRROR. Every test drives the real function on a mounted
#  `TacticalView`. No formula is reimplemented locally, and every threshold
#  comes off the live script (`TV.WAVE_INTERVAL`, `TV.SCAN_NODE_DURATION`,
#  `TV.PING_RADIUS`, `TV.CARRIER_STRIKE_REINFORCEMENT_TIMES`, …) rather than
#  being retyped.
#
#  Behaviour that looks wrong is pinned AS OBSERVED and flagged — search this
#  file for "SUSPECT".
# =============================================================================

const TV = preload("res://scripts/ui/TacticalView.gd")
const TacticalScene = preload("res://scenes/TacticalView.tscn")

const SEED: int = 0x5EED_C0DE
const SECTORS: int = 18
const SECT: int = 3

# Ids the tests mint by hand live well clear of anything a mounted sector
# spawned, so a failure message reads "9000..9006" rather than a collision.
const ID0: int = 9000


func _init() -> void:
	super("MissionResolve")


func run() -> void:
	GameManager.new_campaign(SECTORS, SEED)
	var v := _mount()

	_test_surface()

	# 1 — the per-tick mission tickers, each across a meaningful span.
	_test_defend_wave_gate(v)
	_test_defend_wave_ladder(v)
	_test_scan_node_ladder(v)
	_test_scan_node_reveals(v)
	_test_stealth_encounter_timer(v)
	_test_carrier_strike_reinforcements(v)
	_test_nodes_done_and_depots_lost(v)

	# 2 — escape / delivery callbacks and the primary re-point.
	_test_logistic_transport_escape(v)
	_test_resupply_transport_delivered(v)
	_test_intercept_frigate_escape(v)

	# 3 — the _check_mission outcome ladder.
	_test_check_engage_latch(v)
	_test_check_intercept_tiers(v)
	_test_check_defend_ladder(v)
	_test_check_sweep_battle(v)
	_test_check_relieve(v)
	_test_check_recon(v)
	_test_check_resupply_tiers(v)
	_test_check_logistic_tiers(v)
	_test_check_strike(v)

	# 4 — _on_unit_killed's INTERCEPT forward-kill counting.
	_test_on_unit_killed_forward_kills(v)

	# 5 / 6 — the high-value structural pins.
	_test_reset_parity(v)
	_test_container_aliasing(v)

	_unmount(v)
	GameManager.new_campaign(SECTORS, SEED)


# ---------------------------------------------------------------------------
# Harness — same mount / blank shape as TestMissionSpawn and TestWingCombat.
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
# real sector, so every field a ticker reads has to be zeroed first or the
# assertions read the mount's leftovers.
#
# Containers are `.clear()`ed, never rebound with `= []`: the aliasing tests
# capture references across a `_blank()` boundary, and a rebind here would
# mask exactly the bug they exist to catch.
func _blank(v: Node) -> void:
	v._units.clear()
	v._wing_index.clear()
	v._projectiles.clear()
	v._hazards.clear()
	v._asteroid_hazards.clear()
	v._jump_flashes.clear()
	v._pings.clear()
	v._next_id = ID0
	v._primary_id = -1
	v._carrier_id = -1
	v._carrier_ids.clear()
	v._mission_owner = -1
	v._sim_tick = 0
	v._mission_time = 0.0
	v._mission_state = "active"
	v._end_timer = 0.0
	v._end_label = ""
	v._battle_active = false
	v._local_carrier_lost = false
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
	v._intercept_forward_kills = 0
	v._scan_nodes.clear()
	v._scan_done = false
	v._jump_points.clear()
	v._travel_jps.clear()
	v._encounter_timer = 0.0
	v._carrier_strike_reinforce_idx = 0
	v._mission_engaged_time = -1.0
	v._relieve_relief_reached = false
	v._retreated = false
	v._inspect_id = -1
	v._resupply_runs.clear()
	v._pending_war_kills.clear()
	v._pending_war_losses.clear()
	v._visible_enemy_ids.clear()
	v._visible_friendly_ids.clear()
	for k in v._enemy_killed_by_class:
		v._enemy_killed_by_class[k] = 0
	for k in v._friendly_killed_by_class:
		v._friendly_killed_by_class[k] = 0


# Arm the view with a live mission on a blank battlefield.
func _arm(v: Node, mtype: int, efleet: Dictionary = {}, critical: bool = false,
		sector_idx: int = SECT) -> MissionData:
	var m := MissionData.new()
	m.mission_type = mtype
	m.target_sector_idx = sector_idx
	m.enemy_fleet_snapshot = efleet
	m.friendly_fleet_snapshot = {}
	m.archetype = 0
	m.is_critical = critical
	m.outcome_tier = -1
	v._mission = m
	v._current_sector_idx = sector_idx
	_blank(v)
	return m


func _enemy(v: Node, id: int, type_key: String, pos: Vector2,
		hull: float = 1.0, state: String = "patrol") -> Variant:
	var u = TV.TUnit.new()
	u.id = id
	u.team = 1
	u.unit_type = type_key
	u.position = pos
	u.hull = hull
	u.ai_state = state
	v._units[id] = u
	return u


func _wing(v: Node, id: int, pos: Vector2, detect: float = 400.0) -> Variant:
	var u = TV.TUnit.new()
	u.id = id
	u.team = 0
	u.is_wing = true
	u.ai_controlled = false
	u.unit_type = "FIGHTER"
	u.wing_idx = id
	u.hull = 1.0
	u.position = pos
	u.detect_range = detect
	v._units[id] = u
	return u


# The mission-OWNER carrier. `_carrier_of` resolves the local commander through
# `_carrier_id` whenever `_carrier_ids` is empty (the legacy / test-mount path),
# so setting `_carrier_id` is enough to give `_mission_owner_carrier()` a hull.
func _carrier(v: Node, id: int, pos: Vector2) -> Variant:
	var u = TV.TUnit.new()
	u.id = id
	u.team = 0
	u.is_carrier = true
	u.ai_controlled = false
	u.unit_type = "carrier"
	u.hull = 1.0
	u.position = pos
	v._units[id] = u
	v._carrier_id = id
	return u


func _npc_ally(v: Node, id: int, pos: Vector2, hull: float = 1.0) -> Variant:
	var u = TV.TUnit.new()
	u.id = id
	u.team = 0
	u.unit_type = "cruiser"
	u.is_npc_capital = true
	u.hull = hull
	u.position = pos
	v._units[id] = u
	return u


# A hand-built scan node in the shape `_spawn_recon` appends.
func _node(c: Vector2, revealed: bool = false) -> Dictionary:
	return {
		"center": c,
		"radius": TV.SCAN_NODE_RADIUS,
		"progress": 0.0,
		"done": false,
		"revealed": revealed,
	}


func _outcome(v: Node) -> String:
	return "%s|%s" % [String(v._mission_state), String(v._end_label)]


# ---------------------------------------------------------------------------
# Surface — the names step 16 has to keep reachable.
# ---------------------------------------------------------------------------

func _test_surface() -> void:
	# `const X = preload(...)` resolves to the CLASS; reflection needs a
	# Script-typed local or the whole TestRunner aborts at suite construction
	# (docs/conventions.md § Reflection on scripts).
	var sc: Script = TV
	var have: Dictionary = {}
	for mth in sc.get_script_method_list():
		have[String(mth["name"])] = true

	for name: String in [
			"_tick_defend_waves", "_tick_scan_nodes", "_tick_stealth_encounter",
			"_tick_carrier_strike_reinforcements", "_update_scan_node_reveals",
			"_nodes_done", "_depots_lost",
			"_logistic_transport_escape", "_resupply_transport_delivered",
			"_intercept_frigate_escape", "_resolve_logistic_strike",
			"_check_mission", "_on_unit_killed", "_end_mission",
			"_mission_contact", "_any_player_near_enemy",
			"_carrier_near_npc_ally", "_all_enemies_dead", "_all_type_dead",
			"_all_npc_friendlies_dead",
			"_unload_sector", "_clear_designated_mission",
			"_spawn_next_wave", "_build_defend_waves", "_spawn_recon",
		]:
		ok("TacticalView still exposes %s" % name, have.has(name))

	# The schedule the CARRIER_STRIKE ticker walks. Pinned by value because the
	# ticker's whole contract is "fire once per entry, in order".
	var sched: Array = TV.CARRIER_STRIKE_REINFORCEMENT_TIMES
	eq("CARRIER_STRIKE schedule is two entries", sched.size(), 2)
	approx("…first at 45 s after contact", float(sched[0]), 45.0)
	approx("…second at 120 s after contact", float(sched[1]), 120.0)


# ---------------------------------------------------------------------------
# 1 — the per-tick tickers
# ---------------------------------------------------------------------------

# The Mechanism-A gate in front of the DEFEND wave clock: the timer must not
# run until first contact is stamped OR the wall-clock ceiling is crossed.
func _test_defend_wave_gate(v: Node) -> void:
	_arm(v, MissionData.MissionType.DEFEND, {"frigates": 6, "destroyers": 2})
	var rng := RandomNumberGenerator.new()
	rng.seed = 1
	var waves: Array = v._build_defend_waves(rng, false)
	for w in waves:
		v._wave_data.append(w)
	v._wave_timer = 6.0

	# Un-engaged, under the ceiling → the clock is frozen.
	v._mission_engaged_time = -1.0
	v._mission_time = 0.0
	for _i in 10:
		v._tick_defend_waves(1.0)
	approx("DEFEND wave timer is frozen before contact", v._wave_timer, 6.0)
	eq("…and no wave spawned", int(v._wave_num), 0)
	eq("…and no enemy reached the board", v._units.size(), 0)

	# The wall-clock fallback arms it without any contact at all.
	v._mission_time = TV.DEFEND_WAVE_CEILING
	for _i in 6:
		v._tick_defend_waves(1.0)
	eq("DEFEND_WAVE_CEILING arms the clock with no contact", int(v._wave_num), 1)
	ok("…and the ceiling wave actually spawned hulls", v._units.size() > 0)
	approx("…rearming the timer to WAVE_INTERVAL", v._wave_timer, TV.WAVE_INTERVAL)

	# A resolved mission hard-stops the ticker — a dismissed-debrief player is
	# not fed fresh waves.
	var before: int = int(v._wave_num)
	v._mission_state = "resolved"
	for _i in 60:
		v._tick_defend_waves(1.0)
	eq("a resolved mission stops the DEFEND ticker", int(v._wave_num), before)

	# An empty ladder is a no-op even when fully armed.
	v._mission_state = "active"
	v._wave_data.clear()
	v._wave_timer = 0.5
	v._all_waves_spawned = false
	v._tick_defend_waves(1.0)
	approx("an empty _wave_data leaves the timer alone", v._wave_timer, 0.5)
	ok("…and does not latch _all_waves_spawned", not bool(v._all_waves_spawned))


# The full wave ladder, driven to _all_waves_spawned.
func _test_defend_wave_ladder(v: Node) -> void:
	_arm(v, MissionData.MissionType.DEFEND, {"frigates": 6, "destroyers": 2, "cruisers": 1})
	var rng := RandomNumberGenerator.new()
	rng.seed = 2
	var waves: Array = v._build_defend_waves(rng, false)
	for w in waves:
		v._wave_data.append(w)
	var n_waves: int = v._wave_data.size()
	eq("standard DEFEND builds a 3-wave ladder", n_waves, 3)

	v._mission_engaged_time = 0.0
	v._wave_timer = 6.0

	var seen_counts: Array = []
	var guard: int = 0
	while not bool(v._all_waves_spawned) and guard < 2000:
		var prev: int = int(v._wave_num)
		v._tick_defend_waves(1.0)
		if int(v._wave_num) != prev:
			seen_counts.append(v._units.size())
		guard += 1

	ok("the ladder terminates", guard < 2000)
	eq("_wave_num ends at the ladder length", int(v._wave_num), n_waves)
	ok("_all_waves_spawned latches", bool(v._all_waves_spawned))
	eq("every wave fired exactly once", seen_counts.size(), n_waves)
	# Each wave puts hulls on the board, and the board only ever grows.
	var growing := true
	for i in range(1, seen_counts.size()):
		if int(seen_counts[i]) <= int(seen_counts[i - 1]):
			growing = false
	ok("every wave adds hulls", growing and int(seen_counts[0]) > 0)
	# The first wave fires on the 6 s pre-arm, each later one WAVE_INTERVAL
	# after. Pinned as elapsed sim-seconds so a changed cadence fails here.
	eq("wave cadence is 6 s then WAVE_INTERVAL each",
		guard, 6 + int(TV.WAVE_INTERVAL) * (n_waves - 1))

	# Latched: further ticking spawns nothing more.
	var after: int = v._units.size()
	for _i in 200:
		v._tick_defend_waves(1.0)
	eq("a latched ladder spawns nothing further", v._units.size(), after)
	eq("…and _wave_num stays put", int(v._wave_num), n_waves)


# RECON scanning, driven from a real `_spawn_recon` node set through to
# _scan_done. Pins the reveal gate, the hold duration, the decay rate, the
# per-node done ladder and the _scan_done short-circuit.
func _test_scan_node_ladder(v: Node) -> void:
	_arm(v, MissionData.MissionType.RECON, {"frigates": 2})
	v._spawn_recon({"frigates": 2})
	eq("_spawn_recon lays three nodes", v._scan_nodes.size(), 3)
	var revealed0: int = 0
	for n in v._scan_nodes:
		if bool(n["revealed"]):
			revealed0 += 1
	eq("exactly one node starts revealed", revealed0, 1)

	# Clear the hunters so only the scanning wing is on the board.
	v._units.clear()
	var w = _wing(v, ID0, Vector2(0.0, 0.0))

	# A node nobody is near stays hidden and at zero progress.
	v._tick_scan_nodes(1.0)
	var untouched := 0
	for n in v._scan_nodes:
		if not bool(n["revealed"]) and float(n["progress"]) == 0.0:
			untouched += 1
	eq("un-approached nodes stay hidden at zero progress", untouched, 2)

	# Walk the wing onto each node in turn and hold SCAN_NODE_DURATION.
	var ticks: int = int(TV.SCAN_NODE_DURATION)
	for i in 3:
		var node: Dictionary = v._scan_nodes[i]
		w.position = node["center"]
		# One tick: the reveal pass runs BEFORE the scan pass, so a hidden node
		# the wing is standing on is revealed AND starts scanning in the same
		# frame.
		v._tick_scan_nodes(1.0)
		ok("node %d is revealed by touch" % i, bool(node["revealed"]))
		approx("node %d scans from the first tick" % i, float(node["progress"]), 1.0)
		for _k in (ticks - 1):
			v._tick_scan_nodes(1.0)
		ok("node %d completes after SCAN_NODE_DURATION" % i, bool(node["done"]))
		approx("node %d progress clamps at the duration" % i,
			float(node["progress"]), TV.SCAN_NODE_DURATION)
		eq("_nodes_done() tracks the ladder", v._nodes_done(), i + 1)

	ok("_scan_done latches on the third node", bool(v._scan_done))

	# _scan_done short-circuits the whole ticker: a node reopened afterwards
	# cannot be rescanned.
	v._scan_nodes[0]["done"] = false
	v._scan_nodes[0]["progress"] = 0.0
	w.position = v._scan_nodes[0]["center"]
	v._tick_scan_nodes(1.0)
	approx("_scan_done hard-stops further scanning",
		float(v._scan_nodes[0]["progress"]), 0.0)

	# Progress decay — leaving the zone bleeds progress at delta * 0.4.
	v._scan_done = false
	v._scan_nodes[0]["progress"] = 0.0
	v._tick_scan_nodes(2.0)
	approx("holding builds progress", float(v._scan_nodes[0]["progress"]), 2.0)
	w.position = Vector2(0.0, 0.0)
	v._tick_scan_nodes(1.0)
	approx("leaving the zone bleeds progress at 0.4x delta",
		float(v._scan_nodes[0]["progress"]), 1.6)
	v._tick_scan_nodes(10.0)
	approx("…and the bleed floors at zero",
		float(v._scan_nodes[0]["progress"]), 0.0)

	# Only live, airborne, team-0 WINGS scan. The carrier does not.
	var c = _carrier(v, ID0 + 1, v._scan_nodes[0]["center"])
	v._tick_scan_nodes(1.0)
	approx("the carrier does not scan a node",
		float(v._scan_nodes[0]["progress"]), 0.0)
	v._units.erase(c.id)
	v._carrier_id = -1

	w.position = v._scan_nodes[0]["center"]
	w.docked = true
	v._tick_scan_nodes(1.0)
	approx("a docked wing does not scan", float(v._scan_nodes[0]["progress"]), 0.0)
	w.docked = false
	w.hull = 0.0
	v._tick_scan_nodes(1.0)
	approx("a dead wing does not scan", float(v._scan_nodes[0]["progress"]), 0.0)
	w.hull = 1.0

	# A non-active mission state stops the ticker outright.
	v._mission_state = "success"
	v._tick_scan_nodes(1.0)
	approx("a non-active mission stops the scan ticker",
		float(v._scan_nodes[0]["progress"]), 0.0)
	v._mission_state = "active"


# `_update_scan_node_reveals` in isolation — the three reveal triggers and
# their gates.
func _test_scan_node_reveals(v: Node) -> void:
	var c := Vector2(6000.0, 7000.0)

	# 1. Touch — any friendly inside the node radius.
	_arm(v, MissionData.MissionType.RECON)
	v._scan_nodes.append(_node(c))
	var w = _wing(v, ID0, c + Vector2(TV.SCAN_NODE_RADIUS - 1.0, 0.0))
	v._update_scan_node_reveals()
	ok("touch inside the scan radius reveals", bool(v._scan_nodes[0]["revealed"]))

	# …and just outside it, with a non-sensor airframe, does not.
	_arm(v, MissionData.MissionType.RECON)
	v._scan_nodes.append(_node(c))
	w = _wing(v, ID0, c + Vector2(TV.SCAN_NODE_RADIUS + 1.0, 0.0), 400.0)
	v._update_scan_node_reveals()
	ok("a non-sensor wing just outside the radius does not reveal",
		not bool(v._scan_nodes[0]["revealed"]))

	# 2. Sensor lead — detect_range above the threshold, inside the floor.
	_arm(v, MissionData.MissionType.RECON)
	v._scan_nodes.append(_node(c))
	w = _wing(v, ID0, c + Vector2(TV.SCAN_REVEAL_DETECT_RADIUS - 10.0, 0.0), 1000.0)
	v._update_scan_node_reveals()
	ok("a sensor lead reveals inside SCAN_REVEAL_DETECT_RADIUS",
		bool(v._scan_nodes[0]["revealed"]))

	_arm(v, MissionData.MissionType.RECON)
	v._scan_nodes.append(_node(c))
	w = _wing(v, ID0, c + Vector2(TV.SCAN_REVEAL_DETECT_RADIUS + 10.0, 0.0), 1000.0)
	v._update_scan_node_reveals()
	ok("…and not beyond it", not bool(v._scan_nodes[0]["revealed"]))

	# The detect_range threshold is a hard gate, not a sliding scale: an
	# airframe at or below SCAN_REVEAL_DETECT_THRESHOLD never reveals at range.
	_arm(v, MissionData.MissionType.RECON)
	v._scan_nodes.append(_node(c))
	w = _wing(v, ID0, c + Vector2(900.0, 0.0), TV.SCAN_REVEAL_DETECT_THRESHOLD)
	v._update_scan_node_reveals()
	ok("detect_range == the threshold does not qualify as a sensor lead",
		not bool(v._scan_nodes[0]["revealed"]))

	# 3. Active Ping — any live ping centre inside PING_RADIUS.
	_arm(v, MissionData.MissionType.RECON)
	v._scan_nodes.append(_node(c))
	v._pings.append({"pos": c + Vector2(TV.PING_RADIUS - 10.0, 0.0), "team": 0,
		"ttl": 1.0, "life": 1.0})
	v._update_scan_node_reveals()
	ok("an Active Ping inside PING_RADIUS reveals", bool(v._scan_nodes[0]["revealed"]))

	_arm(v, MissionData.MissionType.RECON)
	v._scan_nodes.append(_node(c))
	v._pings.append({"pos": c + Vector2(TV.PING_RADIUS + 10.0, 0.0), "team": 0,
		"ttl": 1.0, "life": 1.0})
	v._update_scan_node_reveals()
	ok("…and not beyond it", not bool(v._scan_nodes[0]["revealed"]))

	# SUSPECT (pinned as observed, not blessed): the ping reveal does NOT read
	# the ping's "team" field, so a team-1 Scout's ping surfaces RECON nodes
	# for the team-0 player. Every other reveal trigger is team-gated.
	_arm(v, MissionData.MissionType.RECON)
	v._scan_nodes.append(_node(c))
	v._pings.append({"pos": c, "team": 1, "ttl": 1.0, "life": 1.0})
	v._update_scan_node_reveals()
	ok("SUSPECT: an ENEMY ping also reveals a RECON node (no team gate)",
		bool(v._scan_nodes[0]["revealed"]))

	# Non-qualifying friendlies: dead, docked, and the wrong team.
	_arm(v, MissionData.MissionType.RECON)
	v._scan_nodes.append(_node(c))
	var dead = _wing(v, ID0, c)
	dead.hull = 0.0
	var dock = _wing(v, ID0 + 1, c)
	dock.docked = true
	_enemy(v, ID0 + 2, "frigate", c)
	v._update_scan_node_reveals()
	ok("dead / docked / enemy hulls never reveal a node",
		not bool(v._scan_nodes[0]["revealed"]))

	# Reveal is permanent.
	_arm(v, MissionData.MissionType.RECON)
	v._scan_nodes.append(_node(c))
	w = _wing(v, ID0, c)
	v._update_scan_node_reveals()
	w.position = Vector2(0.0, 0.0)
	v._update_scan_node_reveals()
	ok("reveal is permanent once set", bool(v._scan_nodes[0]["revealed"]))

	# An empty node list is a no-op (the early return).
	_arm(v, MissionData.MissionType.RECON)
	v._update_scan_node_reveals()
	eq("an empty node list stays empty", v._scan_nodes.size(), 0)


func _test_stealth_encounter_timer(v: Node) -> void:
	_arm(v, MissionData.MissionType.SWEEP)

	# No ambient jump points → the clock does not run at all.
	v._encounter_timer = 10.0
	v._tick_stealth_encounter(1.0)
	approx("no jump points freezes the encounter clock", v._encounter_timer, 10.0)

	v._jump_points.append(Vector2(18000.0, 7000.0))

	# A non-active mission freezes it too.
	v._mission_state = "resolved"
	v._tick_stealth_encounter(1.0)
	approx("a resolved mission freezes the encounter clock", v._encounter_timer, 10.0)

	# Armed: the clock runs down by delta.
	v._mission_state = "active"
	v._tick_stealth_encounter(1.0)
	approx("the encounter clock runs down by delta", v._encounter_timer, 9.0)
	v._tick_stealth_encounter(4.0)
	approx("…accumulating across ticks", v._encounter_timer, 5.0)

	# Crossing zero rearms it to the fixed 180 s window (and rolls the 3%
	# spawn chance, which may or may not fire — the rearm is the contract).
	v._encounter_timer = 0.5
	v._tick_stealth_encounter(1.0)
	approx("crossing zero rearms the window to 180 s", v._encounter_timer, 180.0)


func _test_carrier_strike_reinforcements(v: Node) -> void:
	var idx: int = _sector_with_neighbour()
	ok("the campaign map has an adjacency to test against", idx >= 0)
	if idx < 0:
		return

	var sect: SectorData = WarStateManager.sectors[idx]
	var saved: Dictionary = {}
	for nb_idx: int in sect.adjacent_indices:
		saved[nb_idx] = WarStateManager.sectors[nb_idx].control

	# -- the gates ---------------------------------------------------------
	_arm(v, MissionData.MissionType.STRIKE, {}, false, idx)
	v._mission_engaged_time = 0.0
	v._mission_time = 1000.0
	v._tick_carrier_strike_reinforcements()
	eq("a non-CARRIER_STRIKE mission never schedules reinforcements",
		int(v._carrier_strike_reinforce_idx), 0)

	_arm(v, MissionData.MissionType.CARRIER_STRIKE, {}, false, idx)
	v._mission = null
	v._tick_carrier_strike_reinforcements()
	eq("a null mission is a no-op", int(v._carrier_strike_reinforce_idx), 0)

	var m := _arm(v, MissionData.MissionType.CARRIER_STRIKE, {}, false, idx)
	v._mission_time = 10000.0
	v._mission_engaged_time = -1.0
	v._tick_carrier_strike_reinforcements()
	eq("the schedule does not run before first contact",
		int(v._carrier_strike_reinforce_idx), 0)
	eq("…and spawns nothing", v._units.size(), 0)

	# -- the ladder, with an enemy-controlled neighbour ---------------------
	for nb_idx: int in sect.adjacent_indices:
		WarStateManager.sectors[nb_idx].control = SectorData.SectorControl.FRIENDLY
	WarStateManager.sectors[int(sect.adjacent_indices[0])].control = \
		SectorData.SectorControl.ENEMY

	var sched: Array = TV.CARRIER_STRIKE_REINFORCEMENT_TIMES
	_blank(v)
	v._mission = m
	v._mission_engaged_time = 0.0

	v._mission_time = float(sched[0]) - 0.1
	v._tick_carrier_strike_reinforcements()
	eq("one tick short of the first window holds",
		int(v._carrier_strike_reinforce_idx), 0)

	v._mission_time = float(sched[0])
	v._tick_carrier_strike_reinforcements()
	eq("the first window advances the index", int(v._carrier_strike_reinforce_idx), 1)
	eq("…spawning 1 destroyer + 2 frigates", v._units.size(), 3)
	eq("…one of them a destroyer", _count_type(v, "destroyer"), 1)
	eq("…two of them frigates", _count_type(v, "frigate"), 2)

	# Each entry fires at most once.
	v._tick_carrier_strike_reinforcements()
	eq("the first window does not re-fire", int(v._carrier_strike_reinforce_idx), 1)
	eq("…and spawns nothing more", v._units.size(), 3)

	v._mission_time = float(sched[1])
	v._tick_carrier_strike_reinforcements()
	eq("the second window advances the index", int(v._carrier_strike_reinforce_idx), 2)
	eq("…spawning a second 3-ship wave", v._units.size(), 6)

	v._mission_time = 100000.0
	v._tick_carrier_strike_reinforcements()
	eq("the schedule is exhausted after its last entry",
		int(v._carrier_strike_reinforce_idx), 2)
	eq("…and nothing further spawns", v._units.size(), 6)

	# -- the adjacency gate: index advances, nothing spawns ----------------
	for nb_idx: int in sect.adjacent_indices:
		WarStateManager.sectors[nb_idx].control = SectorData.SectorControl.FRIENDLY
	_blank(v)
	v._mission = m
	v._mission_engaged_time = 0.0
	v._mission_time = float(sched[0])
	v._tick_carrier_strike_reinforcements()
	eq("no enemy neighbour still burns the schedule slot",
		int(v._carrier_strike_reinforce_idx), 1)
	eq("…but spawns nothing", v._units.size(), 0)

	for nb_idx in saved:
		WarStateManager.sectors[int(nb_idx)].control = saved[nb_idx]


func _test_nodes_done_and_depots_lost(v: Node) -> void:
	_arm(v, MissionData.MissionType.RECON)
	eq("_nodes_done() on an empty list is 0", v._nodes_done(), 0)
	v._scan_nodes.append(_node(Vector2(1.0, 1.0)))
	v._scan_nodes.append(_node(Vector2(2.0, 2.0)))
	v._scan_nodes.append(_node(Vector2(3.0, 3.0)))
	eq("_nodes_done() counts nothing while all are open", v._nodes_done(), 0)
	v._scan_nodes[1]["done"] = true
	eq("_nodes_done() counts a done node", v._nodes_done(), 1)
	v._scan_nodes[0]["done"] = true
	v._scan_nodes[2]["done"] = true
	eq("_nodes_done() counts them all", v._nodes_done(), 3)

	_arm(v, MissionData.MissionType.DEFEND)
	eq("_depots_lost() with no depots is 0", v._depots_lost(), 0)
	for i in 3:
		var d = _enemy(v, ID0 + i, "station", Vector2(float(i), 0.0))
		d.team = 0
		v._depot_ids.append(ID0 + i)
	eq("_depots_lost() counts nothing while all stand", v._depots_lost(), 0)
	var d0 = v._units[ID0]
	d0.hull = 0.0
	eq("a hull-0 depot counts as lost", v._depots_lost(), 1)
	v._units.erase(ID0 + 1)
	eq("a depot erased from _units also counts as lost", v._depots_lost(), 2)


# ---------------------------------------------------------------------------
# 2 — escape / delivery callbacks and the primary re-point
# ---------------------------------------------------------------------------

func _test_logistic_transport_escape(v: Node) -> void:
	_arm(v, MissionData.MissionType.LOGISTIC_STRIKE)
	var ts: Array = []
	for i in 3:
		var t = _enemy(v, ID0 + i, "transport", Vector2(1000.0 * (i + 1), 500.0))
		v._logistic_transport_ids.append(ID0 + i)
		ts.append(t)
	ts[0].is_primary_target = true
	v._primary_id = ID0

	v._logistic_transport_escape(ts[0])
	eq("escape increments _logistic_escaped", int(v._logistic_escaped), 1)
	eq("…shrinks the id list", v._logistic_transport_ids.size(), 2)
	ok("…dropping exactly the escapee's id",
		not v._logistic_transport_ids.has(ID0))
	ok("…erasing it from _units", not v._units.has(ID0))
	ok("…clearing its primary tag", not bool(ts[0].is_primary_target))
	eq("…re-pointing _primary_id at the next live transport",
		int(v._primary_id), ID0 + 1)
	ok("…and tagging that hull as primary", bool(ts[1].is_primary_target))
	ok("…leaving the third transport untagged", not bool(ts[2].is_primary_target))
	ok("…and spawning a jump flash", v._jump_flashes.size() > 0)

	# A non-primary escape must not touch the primary tag.
	v._logistic_transport_escape(ts[2])
	eq("a non-primary escape still counts", int(v._logistic_escaped), 2)
	eq("…shrinks the list", v._logistic_transport_ids.size(), 1)
	eq("…and leaves _primary_id alone", int(v._primary_id), ID0 + 1)

	# The hand-off skips DEAD transports. SUSPECT (pinned as observed): when no
	# live successor exists, `_primary_id` is left pointing at the escapee's id
	# — which this function has just erased from `_units`. Nothing in
	# LOGISTIC_STRIKE reads `_primary_id`, so it is currently harmless, but the
	# resupply twin below clears its tracker to -1 in the same situation.
	_arm(v, MissionData.MissionType.LOGISTIC_STRIKE)
	var a = _enemy(v, ID0, "transport", Vector2(100.0, 100.0))
	var b = _enemy(v, ID0 + 1, "transport", Vector2(200.0, 100.0), 0.0)
	v._logistic_transport_ids.append(ID0)
	v._logistic_transport_ids.append(ID0 + 1)
	a.is_primary_target = true
	v._primary_id = ID0
	v._logistic_transport_escape(a)
	ok("the hand-off skips a dead successor", not bool(b.is_primary_target))
	eq("SUSPECT: _primary_id keeps the escapee's now-stale id",
		int(v._primary_id), ID0)


func _test_resupply_transport_delivered(v: Node) -> void:
	_arm(v, MissionData.MissionType.ESCORT_RESUPPLY)
	var ts: Array = []
	for i in 3:
		var t = _wing(v, ID0 + i, Vector2(1000.0 * (i + 1), 500.0))
		t.is_wing = false
		t.unit_type = "transport"
		v._resupply_transport_ids.append(ID0 + i)
		ts.append(t)
	v._escort_id = ID0
	ts[0].is_primary_target = true

	v._resupply_transport_delivered(ts[0])
	eq("delivery increments _resupply_delivered", int(v._resupply_delivered), 1)
	eq("…shrinks the id list", v._resupply_transport_ids.size(), 2)
	ok("…dropping exactly the delivered id",
		not v._resupply_transport_ids.has(ID0))
	ok("…erasing it from _units", not v._units.has(ID0))
	eq("…re-pointing _escort_id at the next live transport",
		int(v._escort_id), ID0 + 1)
	ok("…and spawning a jump flash", v._jump_flashes.size() > 0)
	# SUSPECT (pinned as observed): unlike the logistic twin this callback does
	# NOT clear is_primary_target on the departing hull, nor set it on the new
	# spearhead — the HUD's PRIMARY ring tracks a different field here.
	ok("SUSPECT: the delivered hull keeps its is_primary_target flag",
		bool(ts[0].is_primary_target))
	ok("SUSPECT: the new _escort_id hull is not tagged primary",
		not bool(ts[1].is_primary_target))

	# A non-escort delivery leaves the tracker alone.
	v._resupply_transport_delivered(ts[2])
	eq("a non-escort delivery still counts", int(v._resupply_delivered), 2)
	eq("…and leaves _escort_id alone", int(v._escort_id), ID0 + 1)

	# No live successor → the tracker goes to -1 (the divergence from the
	# logistic twin noted above).
	_arm(v, MissionData.MissionType.ESCORT_RESUPPLY)
	var a = _wing(v, ID0, Vector2(100.0, 100.0))
	a.is_wing = false
	var b = _wing(v, ID0 + 1, Vector2(200.0, 100.0))
	b.is_wing = false
	b.hull = 0.0
	v._resupply_transport_ids.append(ID0)
	v._resupply_transport_ids.append(ID0 + 1)
	v._escort_id = ID0
	v._resupply_transport_delivered(a)
	eq("with no live successor _escort_id resets to -1", int(v._escort_id), -1)


func _test_intercept_frigate_escape(v: Node) -> void:
	_arm(v, MissionData.MissionType.INTERCEPT)
	var p0 = _enemy(v, ID0, "frigate", Vector2(500.0, 500.0), 1.0, "probe")
	var p1 = _enemy(v, ID0 + 1, "frigate", Vector2(600.0, 500.0), 1.0, "probe")
	# Decoys for the hand-off search: a dead probe, a live frigate that is NOT
	# a probe, and a live probe of the wrong hull class.
	var dead = _enemy(v, ID0 + 2, "frigate", Vector2(700.0, 500.0), 0.0, "probe")
	var patrol = _enemy(v, ID0 + 3, "frigate", Vector2(800.0, 500.0), 1.0, "patrol")
	var destroyer = _enemy(v, ID0 + 4, "destroyer", Vector2(900.0, 500.0), 1.0, "probe")
	p0.is_primary_target = true
	v._primary_id = ID0
	v._intercept_initial = 5

	v._intercept_frigate_escape(p0)
	eq("escape increments _intercept_escaped", int(v._intercept_escaped), 1)
	ok("…erasing the probe from _units", not v._units.has(ID0))
	ok("…clearing its primary tag", not bool(p0.is_primary_target))
	eq("…re-pointing _primary_id at another live probe", int(v._primary_id), ID0 + 1)
	ok("…and tagging that probe", bool(p1.is_primary_target))
	ok("…never picking a dead probe", not bool(dead.is_primary_target))
	ok("…never picking a non-probe frigate", not bool(patrol.is_primary_target))
	ok("…never picking a non-frigate hull", not bool(destroyer.is_primary_target))
	eq("…and leaving _intercept_initial untouched", int(v._intercept_initial), 5)
	ok("…spawning a jump flash", v._jump_flashes.size() > 0)

	# A non-primary escape only moves the counter.
	v._intercept_frigate_escape(p1)
	eq("a second escape counts", int(v._intercept_escaped), 2)
	# p1 WAS primary (it was just handed the tag), so the re-point runs again
	# and finds nothing eligible: pinned as observed.
	eq("SUSPECT: with no eligible successor _primary_id keeps the stale id",
		int(v._primary_id), ID0 + 1)


# ---------------------------------------------------------------------------
# 3 — the _check_mission outcome ladder
# ---------------------------------------------------------------------------

func _test_check_engage_latch(v: Node) -> void:
	# SWEEP with a live destroyer: the ladder cannot resolve, so the only
	# observable is the Mechanism-A latch.
	_arm(v, MissionData.MissionType.SWEEP)
	_enemy(v, ID0, "destroyer", Vector2(10000.0, 7000.0))
	var w = _wing(v, ID0 + 1, Vector2(10000.0 + TV.MISSION_ENGAGE_CONTACT_R + 50.0, 7000.0))
	v._mission_time = 12.0
	v._check_mission()
	approx("no contact leaves _mission_engaged_time unstamped",
		v._mission_engaged_time, -1.0)

	w.position = Vector2(10000.0 + TV.MISSION_ENGAGE_CONTACT_R - 50.0, 7000.0)
	v._check_mission()
	approx("contact stamps _mission_engaged_time with _mission_time",
		v._mission_engaged_time, 12.0)

	# The latch never re-stamps.
	v._mission_time = 99.0
	v._check_mission()
	approx("the latch does not re-stamp", v._mission_engaged_time, 12.0)

	# A dead enemy is not contact.
	_arm(v, MissionData.MissionType.SWEEP)
	_enemy(v, ID0, "destroyer", Vector2(10000.0, 7000.0), 0.0)
	_enemy(v, ID0 + 2, "cruiser", Vector2(10000.0, 7000.0))
	var dead_w = _wing(v, ID0 + 1, Vector2(10000.0, 7000.0))
	dead_w.hull = 0.0
	v._mission_time = 5.0
	v._check_mission()
	approx("a dead friendly on top of an enemy is not contact",
		v._mission_engaged_time, -1.0)

	# DEFEND keys contact off the STATION and the mission owner's carrier, not
	# off the nearest enemy.
	_arm(v, MissionData.MissionType.DEFEND)
	var st = _enemy(v, ID0, "station", Vector2(6000.0, 7000.0))
	st.team = 0
	v._station_id = ID0
	_enemy(v, ID0 + 1, "frigate", Vector2(6000.0, 7000.0))
	_wing(v, ID0 + 2, Vector2(6000.0, 7000.0))
	v._mission_time = 7.0
	v._check_mission()
	approx("DEFEND ignores wing-vs-enemy proximity for the latch",
		v._mission_engaged_time, -1.0)

	_carrier(v, ID0 + 3, Vector2(6000.0 + TV.MISSION_ENGAGE_CONTACT_R - 50.0, 7000.0))
	v._check_mission()
	approx("DEFEND stamps once the owner carrier closes on the station",
		v._mission_engaged_time, 7.0)


func _test_check_intercept_tiers(v: Node) -> void:
	# Live probes block resolution.
	_arm(v, MissionData.MissionType.INTERCEPT)
	v._intercept_initial = 4
	_enemy(v, ID0, "frigate", Vector2(1000.0, 1000.0), 1.0, "probe")
	v._check_mission()
	eq("a live probe blocks resolution", _outcome(v), "active|")
	eq("…and leaves the tier unset", int(v._intercept_outcome_tier), -1)

	# Clean sweep → tier 3.
	_arm(v, MissionData.MissionType.INTERCEPT)
	v._intercept_initial = 4
	v._intercept_escaped = 0
	for i in 4:
		_enemy(v, ID0 + i, "frigate", Vector2(1000.0, 1000.0), 0.0, "probe")
	v._check_mission()
	eq("zero escapes scores tier 3", int(v._intercept_outcome_tier), 3)
	eq("…as a success", _outcome(v), "success|PROBE ELIMINATED — CLEAN SWEEP")

	# Half or more escaped → tier 0 failure.
	_arm(v, MissionData.MissionType.INTERCEPT)
	v._intercept_initial = 4
	v._intercept_escaped = 2
	for i in 2:
		_enemy(v, ID0 + i, "frigate", Vector2(1000.0, 1000.0), 0.0, "probe")
	v._check_mission()
	eq("half the probes escaping scores tier 0", int(v._intercept_outcome_tier), 0)
	eq("…as a failure", _outcome(v), "failure|PROBE BREACHED OUR LINE")

	# Some leaked, under half → tier 1 partial.
	_arm(v, MissionData.MissionType.INTERCEPT)
	v._intercept_initial = 4
	v._intercept_escaped = 1
	for i in 3:
		_enemy(v, ID0 + i, "frigate", Vector2(1000.0, 1000.0), 0.0, "probe")
	v._check_mission()
	eq("one escape under half scores tier 1", int(v._intercept_outcome_tier), 1)
	eq("…as a success", _outcome(v), "success|PROBE TURNED — INTEL LEAKED")

	# `_intercept_initial == 0` floors the divisor at 1, so total/2 == 0 and any
	# escape at all trips the failure branch.
	_arm(v, MissionData.MissionType.INTERCEPT)
	v._intercept_initial = 0
	v._intercept_escaped = 1
	v._check_mission()
	eq("a zero initial count makes any escape a tier-0 failure",
		int(v._intercept_outcome_tier), 0)


func _test_check_defend_ladder(v: Node) -> void:
	# Station destroyed → failure, and it outranks the command-cruiser win.
	_arm(v, MissionData.MissionType.DEFEND)
	var st = _enemy(v, ID0, "station", Vector2(6000.0, 7000.0), 0.0)
	st.team = 0
	v._station_id = ID0
	_enemy(v, ID0 + 1, "cruiser", Vector2(6000.0, 7000.0), 0.0)
	v._command_target_id = ID0 + 1
	v._check_mission()
	eq("a destroyed station fails the mission outright",
		_outcome(v), "failure|STATION DESTROYED")

	# Depots overrun — strictly MORE than half.
	_arm(v, MissionData.MissionType.DEFEND)
	st = _enemy(v, ID0, "station", Vector2(6000.0, 7000.0))
	st.team = 0
	v._station_id = ID0
	for i in 3:
		var d = _enemy(v, ID0 + 10 + i, "station", Vector2(float(i), 0.0))
		d.team = 0
		v._depot_ids.append(ID0 + 10 + i)
	v._depot_initial_count = 3
	var dep0 = v._units[ID0 + 10]
	dep0.hull = 0.0
	v._check_mission()
	eq("1 of 3 depots lost is not an overrun", _outcome(v), "active|")
	var dep1 = v._units[ID0 + 11]
	dep1.hull = 0.0
	v._check_mission()
	eq("2 of 3 depots lost fails the mission",
		_outcome(v), "failure|SUPPLY DEPOTS OVERRUN")

	# Command cruiser destroyed → success.
	_arm(v, MissionData.MissionType.DEFEND)
	st = _enemy(v, ID0, "station", Vector2(6000.0, 7000.0))
	st.team = 0
	v._station_id = ID0
	_enemy(v, ID0 + 1, "cruiser", Vector2(6000.0, 7000.0), 0.0)
	v._command_target_id = ID0 + 1
	v._check_mission()
	eq("the command cruiser dying wins the DEFEND",
		_outcome(v), "success|COMMAND CRUISER DESTROYED")

	# All waves spawned + every enemy dead → success.
	_arm(v, MissionData.MissionType.DEFEND)
	st = _enemy(v, ID0, "station", Vector2(6000.0, 7000.0))
	st.team = 0
	v._station_id = ID0
	_enemy(v, ID0 + 1, "frigate", Vector2(6000.0, 7000.0), 0.0)
	v._check_mission()
	eq("dead enemies alone do not win before the last wave", _outcome(v), "active|")
	v._all_waves_spawned = true
	v._check_mission()
	eq("the last wave cleared wins the DEFEND",
		_outcome(v), "success|STATION DEFENDED")

	# A zero initial depot count disables the overrun test entirely.
	_arm(v, MissionData.MissionType.DEFEND)
	st = _enemy(v, ID0, "station", Vector2(6000.0, 7000.0))
	st.team = 0
	v._station_id = ID0
	v._depot_ids.append(ID0 + 99)      # a depot id that is not in _units
	v._depot_initial_count = 0
	v._check_mission()
	eq("_depot_initial_count == 0 disables the overrun branch",
		_outcome(v), "active|")


func _test_check_sweep_battle(v: Node) -> void:
	# SWEEP keys on DESTROYERS only.
	_arm(v, MissionData.MissionType.SWEEP)
	_enemy(v, ID0, "destroyer", Vector2(1.0, 1.0))
	_enemy(v, ID0 + 1, "frigate", Vector2(1.0, 1.0))
	v._check_mission()
	eq("a live destroyer blocks the SWEEP", _outcome(v), "active|")
	var dd = v._units[ID0]
	dd.hull = 0.0
	v._check_mission()
	eq("the last destroyer dying clears the sector (live frigates ignored)",
		_outcome(v), "success|SECTOR CLEARED")

	# BATTLE — all enemies dead → tier 2 success.
	var m := _arm(v, MissionData.MissionType.BATTLE)
	_enemy(v, ID0, "cruiser", Vector2(1.0, 1.0), 0.0)
	_npc_ally(v, ID0 + 1, Vector2(1.0, 1.0))
	v._check_mission()
	eq("BATTLE wins when the enemy fleet is gone",
		_outcome(v), "success|ENEMY FLEET DESTROYED")
	eq("…stamping outcome_tier 2", int(m.outcome_tier), 2)

	# BATTLE — the NPC line broken → tier 0 failure.
	m = _arm(v, MissionData.MissionType.BATTLE)
	_enemy(v, ID0, "cruiser", Vector2(1.0, 1.0))
	_npc_ally(v, ID0 + 1, Vector2(1.0, 1.0), 0.0)
	v._check_mission()
	eq("BATTLE fails when every NPC capital is dead",
		_outcome(v), "failure|FLEET BROKEN — TACTICAL WITHDRAWAL")
	eq("…stamping outcome_tier 0", int(m.outcome_tier), 0)

	# With no NPC capitals spawned at all the FLEET BROKEN branch cannot trip.
	m = _arm(v, MissionData.MissionType.BATTLE)
	_enemy(v, ID0, "cruiser", Vector2(1.0, 1.0))
	v._check_mission()
	eq("no NPC capitals ever spawned cannot break the line",
		_outcome(v), "active|")


func _test_check_relieve(v: Node) -> void:
	# Before relief is reached the fail is suppressed.
	_arm(v, MissionData.MissionType.RELIEVE)
	_enemy(v, ID0, "cruiser", Vector2(1.0, 1.0))
	_npc_ally(v, ID0 + 1, Vector2(1.0, 1.0), 0.0)
	_carrier(v, ID0 + 2, Vector2(18000.0, 1.0))
	v._mission_time = 0.0
	v._check_mission()
	ok("relief is not reached from far away in the grace window",
		not bool(v._relieve_relief_reached))
	eq("…and the NPC-line fail is suppressed", _outcome(v), "active|")

	# The grace clock latches relief even with the carrier nowhere near.
	v._mission_time = TV.RELIEVE_GRACE_SECONDS
	v._check_mission()
	ok("RELIEVE_GRACE_SECONDS latches relief", bool(v._relieve_relief_reached))
	eq("…and the dead NPC line then fails the mission",
		_outcome(v), "failure|ALLIED FLEET DESTROYED")

	# Proximity latches it too, inside the grace window.
	_arm(v, MissionData.MissionType.RELIEVE)
	_enemy(v, ID0, "cruiser", Vector2(1.0, 1.0))
	_npc_ally(v, ID0 + 1, Vector2(6000.0, 6000.0))
	_carrier(v, ID0 + 2, Vector2(6000.0 + TV.RELIEVE_RELIEF_RANGE + 50.0, 6000.0))
	v._mission_time = 1.0
	v._check_mission()
	ok("just outside RELIEVE_RELIEF_RANGE does not latch relief",
		not bool(v._relieve_relief_reached))
	var rc = v._units[ID0 + 2]
	rc.position = Vector2(6000.0 + TV.RELIEVE_RELIEF_RANGE - 50.0, 6000.0)
	v._check_mission()
	ok("closing inside RELIEVE_RELIEF_RANGE latches relief",
		bool(v._relieve_relief_reached))

	# Clearing the sector wins regardless of the relief latch.
	_arm(v, MissionData.MissionType.RELIEVE)
	_enemy(v, ID0, "cruiser", Vector2(1.0, 1.0), 0.0)
	_npc_ally(v, ID0 + 1, Vector2(6000.0, 6000.0))
	_carrier(v, ID0 + 2, Vector2(18000.0, 1.0))
	v._mission_time = 0.0
	v._check_mission()
	eq("clearing the sector relieves the fleet",
		_outcome(v), "success|ALLIED FLEET RELIEVED")
	ok("…without needing the relief latch", not bool(v._relieve_relief_reached))


func _test_check_recon(v: Node) -> void:
	var m := _arm(v, MissionData.MissionType.RECON)
	v._scan_nodes.append(_node(Vector2(1.0, 1.0)))
	v._check_mission()
	eq("an unfinished scan does not resolve RECON", _outcome(v), "active|")
	eq("…and leaves outcome_tier unset", int(m.outcome_tier), -1)

	v._scan_done = true
	v._check_mission()
	eq("a complete scan wins RECON", _outcome(v), "success|SCAN COMPLETE")
	eq("…stamping outcome_tier 3", int(m.outcome_tier), 3)


func _test_check_resupply_tiers(v: Node) -> void:
	for delivered: int in [3, 2, 1, 0]:
		var m := _arm(v, MissionData.MissionType.ESCORT_RESUPPLY)
		v._resupply_delivered = delivered
		# The transports that did NOT make it stay in _units at hull 0.
		for i in (3 - delivered):
			var lost = _wing(v, ID0 + i, Vector2(1.0, 1.0))
			lost.hull = 0.0
			v._resupply_transport_ids.append(ID0 + i)
		v._check_mission()
		eq("ESCORT_RESUPPLY tier == delivered count (%d)" % delivered,
			int(m.outcome_tier), delivered)
		var labels: Dictionary = {
			3: "success|CONVOY DELIVERED — FULL HONOURS",
			2: "success|CONVOY DELIVERED — PARTIAL",
			1: "failure|ONE SURVIVOR — CONVOY MAULED",
			0: "failure|CONVOY LOST",
		}
		var want: String = String(labels[delivered])
		eq("…resolving as %d" % delivered, _outcome(v), want)

	# A live transport blocks resolution entirely.
	var m2 := _arm(v, MissionData.MissionType.ESCORT_RESUPPLY)
	v._resupply_delivered = 2
	_wing(v, ID0, Vector2(1.0, 1.0))
	v._resupply_transport_ids.append(ID0)
	v._check_mission()
	eq("a live transport blocks the ESCORT_RESUPPLY resolution",
		_outcome(v), "active|")
	eq("…and leaves outcome_tier unset", int(m2.outcome_tier), -1)


func _test_check_logistic_tiers(v: Node) -> void:
	# All three real transports killed → tier 3.
	var m := _arm(v, MissionData.MissionType.LOGISTIC_STRIKE)
	for i in 3:
		_enemy(v, ID0 + i, "transport", Vector2(1.0, 1.0), 0.0)
		v._logistic_transport_ids.append(ID0 + i)
	v._check_mission()
	eq("three real kills score tier 3", int(m.outcome_tier), 3)
	eq("…as CONVOY ANNIHILATED", _outcome(v), "success|CONVOY ANNIHILATED")

	# A DECOY kill does not count toward the ladder.
	m = _arm(v, MissionData.MissionType.LOGISTIC_STRIKE)
	for i in 3:
		var t = _enemy(v, ID0 + i, "transport", Vector2(1.0, 1.0), 0.0)
		v._logistic_transport_ids.append(ID0 + i)
		if i == 2:
			t.is_decoy = true
	v._check_mission()
	eq("a decoy kill does not count", int(m.outcome_tier), 2)
	eq("…scoring CONVOY MAULED", _outcome(v), "success|CONVOY MAULED")

	# One real kill → tier 1 partial failure.
	m = _arm(v, MissionData.MissionType.LOGISTIC_STRIKE)
	_enemy(v, ID0, "transport", Vector2(1.0, 1.0), 0.0)
	v._logistic_transport_ids.append(ID0)
	v._logistic_escaped = 2
	v._check_mission()
	eq("one real kill scores tier 1", int(m.outcome_tier), 1)
	eq("…as a partial failure", _outcome(v), "failure|CONVOY ESCAPED — PARTIAL HIT")

	# Live transports block resolution — unless one has escaped.
	m = _arm(v, MissionData.MissionType.LOGISTIC_STRIKE)
	for i in 3:
		_enemy(v, ID0 + i, "transport", Vector2(1.0, 1.0))
		v._logistic_transport_ids.append(ID0 + i)
	v._check_mission()
	eq("live transports with no escape block resolution", _outcome(v), "active|")
	v._logistic_escaped = 1
	v._check_mission()
	eq("a single escape ends the mission with live transports still up",
		_outcome(v), "failure|CONVOY ESCAPED")
	eq("…at tier 0 (nothing was destroyed)", int(m.outcome_tier), 0)


func _test_check_strike(v: Node) -> void:
	# Primary destroyed → full success.
	var m := _arm(v, MissionData.MissionType.STRIKE)
	var p = _enemy(v, ID0, "cruiser", Vector2(6000.0, 7000.0), 0.0)
	v._primary_id = ID0
	v._check_mission()
	eq("a destroyed STRIKE primary wins", _outcome(v),
		"success|PRIMARY TARGET DESTROYED")
	eq("…at tier 2", int(m.outcome_tier), 2)

	# Crippled and over the escape line → partial success.
	m = _arm(v, MissionData.MissionType.STRIKE)
	p = _enemy(v, ID0, "cruiser", Vector2(TV.WORLD_W - TV.STRIKE_JUMP_OUT_X + 1.0, 7000.0))
	p.strike_crippled = true
	v._primary_id = ID0
	v._check_mission()
	eq("a crippled primary crossing the line is a partial win",
		_outcome(v), "success|TARGET CRIPPLED — ESCAPED")
	eq("…at tier 1", int(m.outcome_tier), 1)

	# Healthy and over the line → failure.
	m = _arm(v, MissionData.MissionType.STRIKE)
	p = _enemy(v, ID0, "cruiser", Vector2(TV.WORLD_W - TV.STRIKE_JUMP_OUT_X + 1.0, 7000.0))
	v._primary_id = ID0
	v._check_mission()
	eq("a healthy primary crossing the line fails the mission",
		_outcome(v), "failure|TARGET ESCAPED")
	eq("…at tier 0", int(m.outcome_tier), 0)

	# Just short of the line resolves nothing.
	m = _arm(v, MissionData.MissionType.STRIKE)
	p = _enemy(v, ID0, "cruiser", Vector2(TV.WORLD_W - TV.STRIKE_JUMP_OUT_X - 1.0, 7000.0))
	v._primary_id = ID0
	v._check_mission()
	eq("one pixel short of the jump-out line does not resolve",
		_outcome(v), "active|")

	# Mechanism-A contact latch for the WITHDRAWING runner.
	_arm(v, MissionData.MissionType.STRIKE)
	p = _enemy(v, ID0, "cruiser", Vector2(6000.0, 7000.0))
	p.strike_armed_runner = true
	v._primary_id = ID0
	var w = _wing(v, ID0 + 1, Vector2(6000.0 + TV.STRIKE_CONTACT_RADIUS + 50.0, 7000.0))
	v._check_mission()
	ok("the armed runner holds until contact", not bool(p.strike_runner))
	w.position = Vector2(6000.0 + TV.STRIKE_CONTACT_RADIUS - 50.0, 7000.0)
	v._check_mission()
	ok("contact latches the runner", bool(p.strike_runner))
	approx("…applying STRIKE_WITHDRAW_SPEED_MUL", p.speed_mul,
		TV.STRIKE_WITHDRAW_SPEED_MUL)
	approx("…and aiming at the far-edge jump-out line", p.strike_jump_out.x,
		TV.WORLD_W - TV.STRIKE_JUMP_OUT_X)
	approx("…on the primary's own y", p.strike_jump_out.y, p.position.y)

	# Mechanism-A contact latch for the REPAIRING posture.
	_arm(v, MissionData.MissionType.STRIKE)
	p = _enemy(v, ID0, "cruiser", Vector2(6000.0, 7000.0))
	p.strike_repair_armed = true
	v._primary_id = ID0
	w = _wing(v, ID0 + 1, Vector2(6000.0 + TV.STRIKE_CONTACT_RADIUS + 50.0, 7000.0))
	v._check_mission()
	ok("the repairing primary does not heal before contact",
		not bool(p.perk_damage_control))
	w.position = Vector2(6000.0 + TV.STRIKE_CONTACT_RADIUS - 50.0, 7000.0)
	v._check_mission()
	ok("contact arms the repair perk", bool(p.perk_damage_control))

	# CARRIER_STRIKE has its own branch — postures do not apply.
	m = _arm(v, MissionData.MissionType.CARRIER_STRIKE)
	p = _enemy(v, ID0, "carrier", Vector2(6000.0, 7000.0), 0.0)
	v._primary_id = ID0
	v._check_mission()
	eq("a destroyed CARRIER_STRIKE primary wins",
		_outcome(v), "success|PRIMARY TARGET DESTROYED")
	eq("…at tier 2", int(m.outcome_tier), 2)


# ---------------------------------------------------------------------------
# 4 — _on_unit_killed's INTERCEPT forward-kill counting
# ---------------------------------------------------------------------------

func _test_on_unit_killed_forward_kills(v: Node) -> void:
	var deep := Vector2(TV.WORLD_W * 0.5 + 1.0, 7000.0)
	var shallow := Vector2(TV.WORLD_W * 0.5, 7000.0)

	# A deep-half probe kill counts.
	_arm(v, MissionData.MissionType.INTERCEPT)
	var a = _wing(v, ID0, Vector2.ZERO)
	var d = _enemy(v, ID0 + 1, "frigate", deep)
	v._on_unit_killed(a, d)
	eq("a deep-half probe kill counts forward", int(v._intercept_forward_kills), 1)
	# The shared bookkeeping must survive any extraction too.
	approx("…zeroing the defender's hull", d.hull, 0.0)
	eq("…crediting the attacker", int(a.kills), 1)
	eq("…and booking the class into the kill ledger",
		int(v._enemy_killed_by_class["frigates"]), 1)
	eq("…and into the streaming war delta",
		int(v._pending_war_kills.get("frigates", 0)), 1)

	# The gate is strictly > WORLD_W * 0.5.
	_arm(v, MissionData.MissionType.INTERCEPT)
	a = _wing(v, ID0, Vector2.ZERO)
	d = _enemy(v, ID0 + 1, "frigate", shallow)
	v._on_unit_killed(a, d)
	eq("exactly at the half-way line does NOT count forward",
		int(v._intercept_forward_kills), 0)

	# A friendly death in the deep half never counts.
	_arm(v, MissionData.MissionType.INTERCEPT)
	a = _enemy(v, ID0, "frigate", Vector2.ZERO)
	var ally = _npc_ally(v, ID0 + 1, deep)
	v._on_unit_killed(a, ally)
	eq("a team-0 death never counts as a forward kill",
		int(v._intercept_forward_kills), 0)
	eq("…but is booked as a friendly loss",
		int(v._friendly_killed_by_class["cruisers"]), 1)

	# Another mission type never counts.
	_arm(v, MissionData.MissionType.SWEEP)
	a = _wing(v, ID0, Vector2.ZERO)
	d = _enemy(v, ID0 + 1, "frigate", deep)
	v._on_unit_killed(a, d)
	eq("a non-INTERCEPT mission never counts forward kills",
		int(v._intercept_forward_kills), 0)

	# No mission at all never counts.
	_arm(v, MissionData.MissionType.INTERCEPT)
	v._mission = null
	a = _wing(v, ID0, Vector2.ZERO)
	d = _enemy(v, ID0 + 1, "frigate", deep)
	v._on_unit_killed(a, d)
	eq("an ambient sector never counts forward kills",
		int(v._intercept_forward_kills), 0)

	# The counter accumulates across kills.
	_arm(v, MissionData.MissionType.INTERCEPT)
	a = _wing(v, ID0, Vector2.ZERO)
	for i in 3:
		v._on_unit_killed(a, _enemy(v, ID0 + 10 + i, "frigate", deep))
	eq("forward kills accumulate", int(v._intercept_forward_kills), 3)


# ---------------------------------------------------------------------------
# 5 — RESET PARITY
# ---------------------------------------------------------------------------

# The scalar half of the block both reset paths share, with the value each one
# must land on. A field dropped from either path fails here; a field added to
# only one path fails the symmetric-difference assertions below.
func _shared_scalars() -> Dictionary:
	return {
		"_station_id": -1,
		"_escort_id": -1,
		"_escort_dest": Vector2.ZERO,
		"_wave_num": 0,
		"_wave_timer": 0.0,
		"_all_waves_spawned": false,
		"_depot_initial_count": 0,
		"_command_target_id": -1,
		"_logistic_escaped": 0,
		"_resupply_delivered": 0,
		"_intercept_initial": 0,
		"_intercept_escaped": 0,
		"_intercept_border_sector": -1,
		"_intercept_outcome_tier": -1,
		"_scan_done": false,
		"_carrier_strike_reinforce_idx": 0,
		"_primary_id": -1,
	}


# The container half of the shared block — all must end empty.
const SHARED_CONTAINERS: Array = ["_wave_data", "_depot_ids", "_scan_nodes",
	"_logistic_transport_ids", "_resupply_transport_ids"]


# Fields ONLY `_unload_sector` clears. `_clear_designated_mission` must leave
# these alone — a mission resolving in place keeps its jump points.
func _unload_only() -> Dictionary:
	return {
		"_encounter_timer": 0.0,
		"_inspect_id": -1,
	}


# Fields ONLY `_clear_designated_mission` touches.
func _clear_only() -> Dictionary:
	return {
		"_mission_owner": -1,
		"_mission_state": "resolved",
		"_end_timer": 0.0,
		"_retreated": false,
	}


# Dirty every field in the cluster with a recognisable sentinel.
func _dirty(v: Node) -> void:
	v._station_id = 11
	v._escort_id = 12
	v._escort_dest = Vector2(123.0, 456.0)
	v._wave_data.append({"frigates": 1})
	v._wave_num = 2
	v._wave_timer = 7.5
	v._all_waves_spawned = true
	v._depot_ids.append(21)
	v._depot_initial_count = 3
	v._command_target_id = 13
	v._logistic_transport_ids.append(31)
	v._logistic_escaped = 4
	v._resupply_transport_ids.append(41)
	v._resupply_delivered = 5
	v._intercept_initial = 6
	v._intercept_escaped = 7
	v._intercept_border_sector = 8
	v._intercept_outcome_tier = 9
	v._scan_nodes.append(_node(Vector2(10.0, 10.0), true))
	v._scan_done = true
	v._carrier_strike_reinforce_idx = 2
	v._primary_id = 14
	# The asymmetric fields.
	v._jump_points.append(Vector2(1.0, 2.0))
	v._travel_jps.append({"pos": Vector2(3.0, 4.0)})
	v._encounter_timer = 55.0
	v._inspect_id = 15
	v._resupply_runs[0] = {"transport": 1, "done": false}
	v._retreated = true
	v._end_timer = 2.8
	v._mission_owner = 7
	v._mission_state = "success"
	# Fields neither path resets (pinned below).
	v._mission_engaged_time = 33.0
	v._relieve_relief_reached = true
	v._intercept_forward_kills = 9


func _test_reset_parity(v: Node) -> void:
	var scalars: Dictionary = _shared_scalars()

	# -- _unload_sector ----------------------------------------------------
	_arm(v, MissionData.MissionType.DEFEND)
	_dirty(v)
	_carrier(v, ID0, Vector2(100.0, 100.0))
	var prop = _enemy(v, ID0 + 1, "station", Vector2(200.0, 200.0))
	prop.team = 0
	v._unload_sector()
	for key in scalars:
		eq("_unload_sector resets %s" % key, v.get(String(key)), scalars[key])
	for key: String in SHARED_CONTAINERS:
		var uarr = v.get(key)
		eq("_unload_sector empties %s" % key, int(uarr.size()), 0)
	for key in _unload_only():
		eq("_unload_sector resets %s" % key, v.get(String(key)), _unload_only()[key])
	eq("_unload_sector clears _jump_points", v._jump_points.size(), 0)
	eq("_unload_sector clears _travel_jps", v._travel_jps.size(), 0)
	eq("_unload_sector clears _resupply_runs", v._resupply_runs.size(), 0)
	# …and keeps the human-commanded fleet while freeing everything else.
	ok("_unload_sector keeps the human carrier", v._units.has(ID0))
	ok("_unload_sector frees ai-controlled props", not v._units.has(ID0 + 1))
	# It is NOT a mission teardown: the designation state is untouched.
	ok("_unload_sector leaves _mission alone", v._mission != null)
	eq("_unload_sector leaves _mission_state alone", String(v._mission_state), "success")
	eq("_unload_sector leaves _retreated alone", bool(v._retreated), true)
	eq("_unload_sector leaves _mission_owner alone", int(v._mission_owner), 7)
	var unload_snapshot: Dictionary = _read(v, scalars.keys())

	# -- _clear_designated_mission ----------------------------------------
	_arm(v, MissionData.MissionType.DEFEND)
	_dirty(v)
	# Mission props the clear path must despawn, plus a generic combatant it
	# must preserve.
	v._station_id = ID0
	var st = _enemy(v, ID0, "station", Vector2(1.0, 1.0))
	st.team = 0
	v._depot_ids.clear()
	v._depot_ids.append(ID0 + 1)
	_enemy(v, ID0 + 1, "station", Vector2(2.0, 2.0))
	v._escort_id = ID0 + 2
	_enemy(v, ID0 + 2, "transport", Vector2(3.0, 3.0))
	v._logistic_transport_ids.clear()
	v._logistic_transport_ids.append(ID0 + 3)
	_enemy(v, ID0 + 3, "transport", Vector2(4.0, 4.0))
	v._resupply_transport_ids.clear()
	v._resupply_transport_ids.append(ID0 + 4)
	_enemy(v, ID0 + 4, "transport", Vector2(5.0, 5.0))
	var ambient = _enemy(v, ID0 + 5, "frigate", Vector2(6.0, 6.0))
	var surviving_primary = _enemy(v, ID0 + 6, "cruiser", Vector2(7.0, 7.0))
	surviving_primary.is_primary_target = true
	v._primary_id = ID0 + 6

	v._clear_designated_mission()
	for key in scalars:
		eq("_clear_designated_mission resets %s" % key, v.get(String(key)), scalars[key])
	for key: String in SHARED_CONTAINERS:
		var carr = v.get(key)
		eq("_clear_designated_mission empties %s" % key, int(carr.size()), 0)
	for key in _clear_only():
		eq("_clear_designated_mission sets %s" % key,
			v.get(String(key)), _clear_only()[key])
	eq("_clear_designated_mission nulls _mission", v._mission, null)
	# Mission props despawned, ambient combatants preserved.
	for pid: int in [ID0, ID0 + 1, ID0 + 2, ID0 + 3, ID0 + 4]:
		ok("…despawns mission prop %d" % pid, not v._units.has(pid))
	ok("…preserves the ambient combatant", v._units.has(ambient.id))
	ok("…preserves a surviving objective hull", v._units.has(surviving_primary.id))
	ok("…but strips its PRIMARY tag",
		not bool(surviving_primary.is_primary_target))
	# The deliberate asymmetry: it does NOT clear the sector's jump points.
	eq("_clear_designated_mission leaves _jump_points alone",
		v._jump_points.size(), 1)
	eq("…leaves _travel_jps alone", v._travel_jps.size(), 1)
	approx("…leaves _encounter_timer alone", v._encounter_timer, 55.0)
	eq("…leaves _inspect_id alone", int(v._inspect_id), 15)
	eq("…leaves _resupply_runs alone", v._resupply_runs.size(), 1)
	var clear_snapshot: Dictionary = _read(v, scalars.keys())

	# -- the two agree on the shared set ----------------------------------
	eq("the two reset paths agree on every shared field",
		str(unload_snapshot), str(clear_snapshot))

	# -- what NEITHER resets (pinned as observed) --------------------------
	# SUSPECT: `_mission_engaged_time`, `_relieve_relief_reached` and
	# `_intercept_forward_kills` are in the same bookkeeping cluster but are
	# zeroed only by `_load_sector`. Resolving a mission in place and then
	# designating a new one in the SAME sector therefore inherits the previous
	# mission's contact latch and forward-kill tally.
	approx("SUSPECT: neither path resets _mission_engaged_time",
		v._mission_engaged_time, 33.0)
	ok("SUSPECT: neither path resets _relieve_relief_reached",
		bool(v._relieve_relief_reached))
	eq("SUSPECT: neither path resets _intercept_forward_kills",
		int(v._intercept_forward_kills), 9)


func _read(v: Node, keys: Array) -> Dictionary:
	var out: Dictionary = {}
	for k in keys:
		out[String(k)] = v.get(String(k))
	return out


# ---------------------------------------------------------------------------
# 6 — CONTAINER ALIASING
#
# Every one of these containers is mutated THROUGH the member reference. A
# `MissionState` accessor that returns a `.duplicate()` would turn the
# mutations into no-ops the caller never sees. Each test captures the live
# reference first, drives a real mutator, then checks BOTH object identity and
# that the mutation is visible through the captured reference.
# ---------------------------------------------------------------------------

func _test_container_aliasing(v: Node) -> void:
	# -- _wave_data: cleared by both reset paths --------------------------
	_arm(v, MissionData.MissionType.DEFEND)
	v._wave_data.append({"frigates": 1})
	var wave_ref = v._wave_data
	v._unload_sector()
	ok("_wave_data is still the same object after _unload_sector",
		is_same(wave_ref, v._wave_data))
	eq("…and the .clear() is visible through a held reference",
		wave_ref.size(), 0)

	# -- _depot_ids: cleared through the reference ------------------------
	_arm(v, MissionData.MissionType.DEFEND)
	v._depot_ids.append(5)
	var depot_ref = v._depot_ids
	v._clear_designated_mission()
	ok("_depot_ids is still the same object after the clear path",
		is_same(depot_ref, v._depot_ids))
	eq("…and the .clear() is visible through a held reference",
		depot_ref.size(), 0)

	# -- _logistic_transport_ids: .erase() through the reference ----------
	_arm(v, MissionData.MissionType.LOGISTIC_STRIKE)
	var t0 = _enemy(v, ID0, "transport", Vector2(1.0, 1.0))
	_enemy(v, ID0 + 1, "transport", Vector2(2.0, 2.0))
	v._logistic_transport_ids.append(ID0)
	v._logistic_transport_ids.append(ID0 + 1)
	var log_ref = v._logistic_transport_ids
	v._logistic_transport_escape(t0)
	ok("_logistic_transport_ids keeps its identity across an escape",
		is_same(log_ref, v._logistic_transport_ids))
	eq("…and the .erase() is visible through a held reference", log_ref.size(), 1)
	eq("…dropping the right id", int(log_ref[0]), ID0 + 1)

	# -- _resupply_transport_ids: .erase() through the reference ----------
	_arm(v, MissionData.MissionType.ESCORT_RESUPPLY)
	var r0 = _wing(v, ID0, Vector2(1.0, 1.0))
	r0.is_wing = false
	var r1 = _wing(v, ID0 + 1, Vector2(2.0, 2.0))
	r1.is_wing = false
	v._resupply_transport_ids.append(ID0)
	v._resupply_transport_ids.append(ID0 + 1)
	var res_ref = v._resupply_transport_ids
	v._resupply_transport_delivered(r0)
	ok("_resupply_transport_ids keeps its identity across a delivery",
		is_same(res_ref, v._resupply_transport_ids))
	eq("…and the .erase() is visible through a held reference", res_ref.size(), 1)
	eq("…dropping the right id", int(res_ref[0]), ID0 + 1)

	# -- _scan_nodes: the deep case ---------------------------------------
	# A shallow Array.duplicate() would still pass the element-dict checks but
	# fail the .append() check; a deep duplicate() fails all of them. Both
	# layers are asserted.
	_arm(v, MissionData.MissionType.RECON)
	var nodes_ref = v._scan_nodes
	v._spawn_recon({"frigates": 1})
	ok("_scan_nodes keeps its identity across _spawn_recon",
		is_same(nodes_ref, v._scan_nodes))
	eq("…and the builder's appends land in the held reference",
		nodes_ref.size(), 3)

	v._units.clear()
	var node_ref: Dictionary = v._scan_nodes[0]
	node_ref["revealed"] = false
	node_ref["progress"] = 0.0
	node_ref["done"] = false
	ok("the element dict is the same object as the live node",
		is_same(node_ref, v._scan_nodes[0]))

	# Drive the real reveal pass and assert it wrote into the HELD dict.
	_wing(v, ID0, node_ref["center"])
	v._update_scan_node_reveals()
	ok("_update_scan_node_reveals writes through the element reference",
		bool(node_ref["revealed"]))

	# Drive the real scan ticker and assert progress lands in the HELD dict.
	v._tick_scan_nodes(1.0)
	ok("_tick_scan_nodes writes progress through the element reference",
		float(node_ref["progress"]) > 0.0)
	for _i in int(TV.SCAN_NODE_DURATION):
		v._tick_scan_nodes(1.0)
	ok("…and the done flag too", bool(node_ref["done"]))
	eq("…which is what _nodes_done() reads back", v._nodes_done(), 1)


# ---------------------------------------------------------------------------
# Small shared helpers
# ---------------------------------------------------------------------------

func _count_type(v: Node, type_key: String) -> int:
	var n: int = 0
	for u in v._units.values():
		if String(u.unit_type) == type_key:
			n += 1
	return n


func _sector_with_neighbour() -> int:
	for i in WarStateManager.sectors.size():
		var s: SectorData = WarStateManager.sectors[i]
		if not s.adjacent_indices.is_empty():
			return i
	return -1
