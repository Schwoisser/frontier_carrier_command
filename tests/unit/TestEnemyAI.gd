extends "res://tests/TestBase.gd"

# =============================================================================
#  TestEnemyAI — characterisation of the enemy / NPC AI cluster.
#
#  Written for RefactorPlan Phase 4 step 14, which moves the eighteen enemy-AI
#  functions out of TacticalView.gd into scripts/sim/EnemyAI.gd. Before this
#  suite every one of them had ZERO coverage: the capital state machine, the
#  hangar launch cadence, the focus broker, the alpha strike, the wing state
#  machine, the target scorer and the follower logic were all guarded only by
#  the golden determinism fixture — which tells you THAT the sim changed, not
#  which function changed or how.
#
#  CHARACTERISATION, not specification. Every number below was read off the
#  live code. The suite pins the observable contract — state transitions, the
#  exact fields each branch stamps, the gates that abort, the RNG key the
#  launch scatter is derived from, and the iteration order the tie-breaks
#  depend on — so a move has to be deliberate to change any of it.
#
#  Deliberately NOT mirrored: no scoring formula is reimplemented here. The
#  scorer is driven for real and the suite asserts the RATIO it returns against
#  the base distance, so the per-airframe weights are read out of the function
#  rather than recomputed next to it.
#
#  Three contracts get extra attention because they cross module boundaries:
#
#   * `_target_score` is handed to TacticalBotController.decide() as `score_fn`.
#     Its per-airframe weights are a cross-module contract.
#   * `_tick_enemy_focus` is a cadence/hysteresis broker on `_mission_time`
#     floats — WHEN a focus flip happens is sim state, so the cadence and the
#     lock window are asserted, not just the pick.
#   * `_launch_enemy_wing`'s scatter is SimRandom-keyed off
#     (_SALT_ENEMY_LAUNCH, _sim_tick, craft id). The test replays that exact
#     key chain with the real SimRandom, so an added, dropped or reordered
#     draw fails even when the scatter still "looks random".
# =============================================================================

const TV = preload("res://scripts/ui/TacticalView.gd")
const TacticalScene = preload("res://scenes/TacticalView.tscn")
const SimRand = preload("res://scripts/net/SimRandom.gd")

const SEED: int = 0x5EED_4417
const SECTORS: int = 18

# Steering turn rate used by every test that asserts WHICH POINT an AI arm
# steers at. `WingCombat.rotate_toward` clamps each frame's rotation to
# `turn_rate * delta`, so a realistic turn rate only moves `facing` partway
# toward the destination and the assertion would pin the clamp instead of the
# choice. The clamp is WingCombat's contract (covered by TestPhysics) and is
# NOT part of the cluster being extracted here; these tests are about which
# destination each arm picks. TURN_SNAP * the deltas used below always exceeds
# PI, so `facing` lands exactly on the bearing to the chosen point and the
# assertion reads out the destination and nothing else.
const TURN_SNAP := 50.0


func _init() -> void:
	super("EnemyAI")


func run() -> void:
	GameManager.new_campaign(SECTORS, SEED)
	var v := _mount()

	_test_function_surface()

	_test_nearest_in_range(v)
	_test_capital_ai_station(v)
	_test_capital_ai_patrol(v)
	_test_capital_ai_pursue(v)
	_test_capital_ai_attack(v)
	_test_capital_ai_advance(v)
	_test_capital_ai_hunt(v)
	_test_capital_ai_probe(v)
	_test_capital_ai_ambush(v)
	_test_capital_ai_carrier_drift_gate(v)
	_test_move_npc_capital(v)

	_test_move_enemy_dispatch(v)
	_test_tick_enemy_hangar(v)
	_test_tick_enemy_focus(v)
	_test_launch_enemy_wing(v)
	_test_launch_enemy_alpha_strike(v)

	_test_move_enemy_wing_rtb_gates(v)
	_test_move_enemy_wing_target_drop(v)
	_test_move_enemy_wing_lost_contact(v)
	_test_pick_enemy_wing_target(v)
	_test_visible_to(v)
	_test_target_score(v)
	_test_bomber_target_weight(v)
	_test_bomber_pick_capital(v)
	_test_enemy_wing_rtb(v)
	_test_enemy_wing_loiter(v)
	_test_move_follower(v)
	_test_follower_pick_target(v)

	_unmount(v)
	GameManager.new_campaign(SECTORS, SEED)


# ---------------------------------------------------------------------------
# Harness
# ---------------------------------------------------------------------------

func _mount() -> Node:
	var view: Node = TacticalScene.instantiate()
	view.set_process(false)
	(Engine.get_main_loop() as SceneTree).root.add_child(view)
	return view


func _unmount(view: Node) -> void:
	(Engine.get_main_loop() as SceneTree).root.remove_child(view)
	view.free()


# Blank battlefield. Mounting the scene loads a real sector, so every surface
# the AI reads has to be emptied before a test lays its own units down.
func _clear(v: Node) -> void:
	v._units.clear()
	v._wing_index.clear()
	v._projectiles = []
	v._hazards = []
	v._scan_nodes = []
	v._mission_time = 0.0
	v._sim_tick = 0
	v._carrier_id = -1
	v._primary_id = -1
	v._visible_enemy_ids.clear()
	v._visible_friendly_ids.clear()
	v._vis_units_by_team[0] = []
	v._vis_units_by_team[1] = []
	v._grid_t0.clear()
	v._grid_t1.clear()
	v._team_roster_key = [Vector3i(-1, -1, -1), Vector3i(-1, -1, -1)]


# Register a unit under its own id. _units insertion order is the canonical
# order every tie-break downstream depends on, so tests add in a fixed order.
func _add(v: Node, u) -> Variant:
	v._units[u.id] = u
	if u.is_wing:
		v._register_wing_craft(u)
	return u


# Publish every live unit to BOTH sides' visibility, in _units insertion order
# — the same materialisation _update_visibility does at the end of its pass.
# Also rebuilds the spatial grid and invalidates the per-tick team rosters.
func _see_all(v: Node) -> void:
	v._visible_enemy_ids.clear()
	v._visible_friendly_ids.clear()
	var vis0: Array = []
	var vis1: Array = []
	for u in v._units.values():
		if u.hull <= 0.0 or u.docked:
			continue
		if u.team == 1:
			v._visible_enemy_ids[u.id] = true
			vis0.append(u)
		else:
			v._visible_friendly_ids[u.id] = true
			vis1.append(u)
	v._vis_units_by_team[0] = vis0
	v._vis_units_by_team[1] = vis1
	v._team_roster_key = [Vector3i(-1, -1, -1), Vector3i(-1, -1, -1)]
	v._rebuild_unit_grid()


func _unit(id: int, team: int, type_key: String, pos: Vector2):
	var u = TV.TUnit.new()
	u.id = id
	u.team = team
	u.unit_type = type_key
	u.position = pos
	u.hull = 1.0
	u.ai_controlled = (team == 1)
	return u


func _wing_craft(id: int, team: int, type_key: String, pos: Vector2,
		widx: int, cidx: int):
	var u = _unit(id, team, type_key, pos)
	u.is_wing = true
	u.wing_idx = widx
	u.craft_idx = cidx
	return u


# ---------------------------------------------------------------------------
# Surface — the eighteen names the extraction has to keep reachable.
# ---------------------------------------------------------------------------

func _test_function_surface() -> void:
	var sc: Script = TV
	var have: Dictionary = {}
	for m in sc.get_script_method_list():
		have[String(m["name"])] = true
	var expected: Array = [
		"_capital_ai_step", "_nearest_in_range", "_move_npc_capital",
		"_move_enemy", "_tick_enemy_hangar", "_tick_enemy_focus",
		"_launch_enemy_wing", "_launch_enemy_alpha_strike", "_move_enemy_wing",
		"_pick_enemy_wing_target", "_visible_to", "_target_score",
		"_bomber_target_weight", "_bomber_pick_capital", "_enemy_wing_rtb",
		"_enemy_wing_loiter", "_move_follower", "_follower_pick_target",
	]
	eq("the cluster is 18 functions", expected.size(), 18)
	var missing: Array = []
	for n in expected:
		if not have.has(n):
			missing.append(n)
	eq("every enemy-AI entry point is reachable on TacticalView: %s" % str(missing),
		missing, [])


# ---------------------------------------------------------------------------
# _nearest_in_range — the team→helper dispatch
# ---------------------------------------------------------------------------

func _test_nearest_in_range(v: Node) -> void:
	_clear(v)
	var origin := Vector2(5000.0, 5000.0)
	_add(v, _unit(1, 0, "frigate", origin + Vector2(300.0, 0.0)))
	_add(v, _unit(2, 0, "frigate", origin + Vector2(100.0, 0.0)))
	_add(v, _unit(3, 1, "frigate", origin + Vector2(250.0, 0.0)))
	_see_all(v)

	# team == 0 asks for the nearest FRIENDLY; team == 1 the nearest enemy.
	var f = v._nearest_in_range(origin, 0, 1000.0)
	ok("team 0 resolves to a team-0 unit", f != null and f.team == 0)
	eq("…and picks the nearest one", f.id if f else -1, 2)
	var e = v._nearest_in_range(origin, 1, 1000.0)
	ok("team 1 resolves to a team-1 unit", e != null and e.team == 1)
	eq("…and picks the nearest one", e.id if e else -1, 3)

	# The range cap is EXCLUSIVE: best_d2 starts at max_dist² and the compare
	# is a strict <, so a unit sitting exactly on the ring is not returned.
	eq("a unit exactly at max_dist is out of range",
		v._nearest_in_range(origin, 0, 100.0), null)
	ok("one pixel further out it is in range",
		v._nearest_in_range(origin, 0, 100.01) != null)

	# Dead and docked units are pre-filtered out of the grid.
	(v._units[2] as Object).hull = 0.0
	_see_all(v)
	eq("a dead unit is skipped", v._nearest_in_range(origin, 0, 1000.0).id, 1)
	(v._units[2] as Object).hull = 1.0
	(v._units[2] as Object).docked = true
	_see_all(v)
	eq("a docked unit is skipped", v._nearest_in_range(origin, 0, 1000.0).id, 1)

	_clear(v)
	eq("an empty grid returns null", v._nearest_in_range(origin, 0, 9999.0), null)


# ---------------------------------------------------------------------------
# _capital_ai_step — one test per ai_state arm
# ---------------------------------------------------------------------------

func _test_capital_ai_station(v: Node) -> void:
	_clear(v)
	var origin := Vector2(5000.0, 5000.0)
	# speed < 1.0 is the station branch: rotate toward a target inside
	# attack_range * 2.0, never translate.
	var station = _unit(1, 1, "station", origin)
	station.is_station = true
	station.speed = 0.0
	station.attack_range = 200.0
	station.turn_rate = TURN_SNAP
	station.facing = PI
	_add(v, station)
	_add(v, _unit(2, 0, "frigate", origin + Vector2(0.0, 300.0)))
	_see_all(v)

	v._capital_ai_step(station, 1.0, 0)
	eq("a station never moves", station.position, origin)
	approx("…but turns to face the threat", station.facing, PI / 2.0)

	# Outside attack_range * 2.0 nothing happens at all.
	station.facing = PI
	(v._units[2] as Object).position = origin + Vector2(0.0, 500.0)
	_see_all(v)
	v._capital_ai_step(station, 1.0, 0)
	approx("…and holds its heading when nothing is within 2x attack_range",
		station.facing, PI)


func _test_capital_ai_patrol(v: Node) -> void:
	_clear(v)
	var origin := Vector2(5000.0, 5000.0)
	var u = _unit(1, 1, "frigate", origin)
	u.ai_state = "patrol"
	u.detect_range = 400.0
	u.patrol_center = origin
	u.patrol_radius = 150.0
	u.speed = 60.0
	_add(v, u)
	_see_all(v)

	# Nothing in detect range — the orbit angle advances and the state holds.
	v._capital_ai_step(u, 0.5, 0)
	approx("patrol advances the orbit angle by delta * speed / 3000",
		u.patrol_angle, 0.5 * (60.0 / 3000.0))
	eq("…and stays in patrol", u.ai_state, "patrol")
	eq("…with no target", u.target_id, -1)

	# A friendly inside detect_range flips straight to pursue.
	_add(v, _unit(7, 0, "frigate", origin + Vector2(200.0, 0.0)))
	_see_all(v)
	v._capital_ai_step(u, 0.1, 0)
	eq("a contact inside detect_range flips patrol to pursue", u.ai_state, "pursue")
	eq("…and latches its id", u.target_id, 7)


func _test_capital_ai_pursue(v: Node) -> void:
	_clear(v)
	var origin := Vector2(5000.0, 5000.0)
	var u = _unit(1, 1, "frigate", origin)
	u.ai_state = "pursue"
	u.detect_range = 400.0
	u.attack_range = 200.0
	u.target_id = 7
	var tgt = _unit(7, 0, "frigate", origin + Vector2(300.0, 0.0))
	_add(v, u)
	_add(v, tgt)
	_see_all(v)

	# Outside attack_range * 0.85, inside detect_range * 1.6 → keep closing.
	v._capital_ai_step(u, 0.1, 0)
	eq("pursue holds while the target is between the two rings", u.ai_state, "pursue")

	# Inside attack_range * 0.85 (= 170) → attack.
	tgt.position = origin + Vector2(169.0, 0.0)
	_see_all(v)
	v._capital_ai_step(u, 0.1, 0)
	eq("inside attack_range * 0.85 pursue becomes attack", u.ai_state, "attack")

	# Beyond detect_range * 1.6 (= 640) → give up. Non-aggressive → patrol.
	u.ai_state = "pursue"
	tgt.position = origin + Vector2(700.0, 0.0)
	_see_all(v)
	v._capital_ai_step(u, 0.1, 0)
	eq("beyond detect_range * 1.6 a passive unit falls back to patrol",
		u.ai_state, "patrol")
	eq("…and drops the target", u.target_id, -1)

	# Aggressive units fall back to advance instead.
	u.ai_state = "pursue"
	u.target_id = 7
	u.is_aggressive = true
	v._capital_ai_step(u, 0.1, 0)
	eq("an aggressive unit falls back to advance", u.ai_state, "advance")

	# Dead target, nothing else in range → same fallback, one frame earlier.
	u.ai_state = "pursue"
	u.target_id = 7
	u.is_aggressive = false
	tgt.hull = 0.0
	_see_all(v)
	v._capital_ai_step(u, 0.1, 0)
	eq("a dead target with no replacement drops to patrol", u.ai_state, "patrol")
	eq("…clearing target_id", u.target_id, -1)

	# Dead target WITH a replacement in range: pursue retargets in place and
	# does NOT change state (the attack arm, by contrast, rewinds to pursue).
	tgt.hull = 1.0
	tgt.position = origin + Vector2(1000.0, 0.0)
	var other = _unit(9, 0, "frigate", origin + Vector2(150.0, 0.0))
	_add(v, other)
	u.ai_state = "pursue"
	u.target_id = 7
	(v._units[7] as Object).hull = 0.0
	_see_all(v)
	v._capital_ai_step(u, 0.1, 0)
	eq("a dead target is swapped for the nearest replacement", u.target_id, 9)
	eq("…without leaving pursue", u.ai_state, "pursue")


func _test_capital_ai_attack(v: Node) -> void:
	_clear(v)
	var origin := Vector2(5000.0, 5000.0)
	var u = _unit(1, 1, "frigate", origin)
	u.ai_state = "attack"
	u.detect_range = 400.0
	u.attack_range = 200.0
	u.target_id = 7
	var tgt = _unit(7, 0, "frigate", origin + Vector2(150.0, 0.0))
	_add(v, u)
	_add(v, tgt)
	_see_all(v)

	# NOTE: the attack arm calls _steer_toward, so `u` MOVES on every call —
	# up to accel * delta² px per frame. Each boundary case below re-anchors
	# the unit first; without that, the "too far" case silently closed back
	# inside the ring and the assertion tested nothing.
	v._capital_ai_step(u, 0.1, 0)
	eq("attack holds while the target is inside attack_range * 1.15",
		u.ai_state, "attack")
	ok("…and the attack arm steers (it does not hold station)",
		u.position != origin)

	u.position = origin
	u.velocity = Vector2.ZERO
	# 229 not 230: Vector2 is 32-bit, `attack_range * 1.15` is 64-bit
	# (229.99999999999997), so a value ON the ring compares unpredictably
	# across the width boundary. One pixel inside is the honest guard.
	tgt.position = origin + Vector2(229.0, 0.0)
	_see_all(v)
	v._capital_ai_step(u, 0.1, 0)
	eq("just inside attack_range * 1.15 still holds attack", u.ai_state, "attack")

	u.ai_state = "attack"
	u.position = origin
	u.velocity = Vector2.ZERO
	tgt.position = origin + Vector2(231.0, 0.0)   # > 200 * 1.15
	_see_all(v)
	v._capital_ai_step(u, 0.1, 0)
	eq("past attack_range * 1.15 attack rewinds to pursue", u.ai_state, "pursue")

	# Dead target with a replacement: attack rewinds to pursue (unlike the
	# pursue arm, which retargets in place).
	u.ai_state = "attack"
	u.position = origin
	u.velocity = Vector2.ZERO
	tgt.hull = 0.0
	_add(v, _unit(9, 0, "frigate", origin + Vector2(120.0, 0.0)))
	_see_all(v)
	v._capital_ai_step(u, 0.1, 0)
	eq("a dead target is replaced", u.target_id, 9)
	eq("…and attack rewinds to pursue", u.ai_state, "pursue")


func _test_capital_ai_advance(v: Node) -> void:
	_clear(v)
	var origin := Vector2(5000.0, 5000.0)
	var u = _unit(1, 1, "frigate", origin)
	u.ai_state = "advance"
	u.detect_range = 400.0
	u.turn_rate = TURN_SNAP
	_add(v, u)
	# Far outside detect_range — advance closes anyway (no range cap).
	_add(v, _unit(7, 0, "frigate", origin + Vector2(0.0, 5000.0)))
	_see_all(v)

	v._capital_ai_step(u, 0.1, 0)
	eq("advance keeps its state while nothing is detected", u.ai_state, "advance")
	eq("…and acquires nothing", u.target_id, -1)
	approx("…but steers at the nearest opponent regardless of range",
		u.facing, PI / 2.0)

	# Once a contact enters detect_range the arm flips to pursue instead.
	_add(v, _unit(8, 0, "frigate", origin + Vector2(100.0, 0.0)))
	_see_all(v)
	v._capital_ai_step(u, 0.1, 0)
	eq("a contact inside detect_range flips advance to pursue", u.ai_state, "pursue")
	eq("…and latches it", u.target_id, 8)

	# Guard for the TURN_SNAP convention above: with a REALISTIC turn rate the
	# heading does NOT snap, it advances by exactly turn_rate * delta. Pinned
	# here so the rest of the suite's snap assertions stay honest about why
	# they snap.
	_clear(v)
	var slow = _unit(1, 1, "frigate", origin)
	slow.ai_state = "advance"
	slow.detect_range = 1.0
	slow.turn_rate = 2.0
	slow.facing = 0.0
	_add(v, slow)
	_add(v, _unit(7, 0, "frigate", origin + Vector2(0.0, 5000.0)))
	_see_all(v)
	v._capital_ai_step(slow, 0.1, 0)
	approx("rotation is clamped to turn_rate * delta, it does not snap",
		slow.facing, 0.2)


func _test_capital_ai_hunt(v: Node) -> void:
	_clear(v)
	var origin := Vector2(5000.0, 5000.0)
	var u = _unit(1, 1, "frigate", origin)
	u.ai_state = "hunt"
	u.detect_range = 400.0
	_add(v, u)
	var prey = _unit(7, 0, "frigate", origin + Vector2(0.0, 6000.0))
	_add(v, prey)
	_see_all(v)

	v._capital_ai_step(u, 0.1, 0)
	eq("hunt commits a waypoint on the nearest opponent",
		u.search_waypoint, prey.position)
	approx("…and arms the repath timer, minus this frame's delta",
		u.search_repath_timer, TV.SEARCH_REPATH_INTERVAL - 0.1)

	# The waypoint is COMMITTED between repaths — moving the prey mid-interval
	# must not move the search vector.
	prey.position = origin + Vector2(6000.0, 0.0)
	_see_all(v)
	var committed: Vector2 = u.search_waypoint
	v._capital_ai_step(u, 0.1, 0)
	eq("the waypoint is held until the repath timer expires",
		u.search_waypoint, committed)

	u.search_repath_timer = 0.0
	v._capital_ai_step(u, 0.1, 0)
	eq("…and repaths once it does", u.search_waypoint, prey.position)

	# With nothing to hunt, the search vector falls back to the scan-node
	# centroid, which with no nodes is the middle of the world.
	v._units.erase(7)
	_see_all(v)
	u.search_repath_timer = 0.0
	v._capital_ai_step(u, 0.1, 0)
	eq("an empty board sends the hunter to the world centre",
		u.search_waypoint, Vector2(TV.WORLD_W * 0.5, TV.WORLD_H * 0.5))


func _test_capital_ai_probe(v: Node) -> void:
	_clear(v)
	var origin := Vector2(5000.0, 5000.0)
	var u = _unit(1, 1, "frigate", origin)
	u.ai_state = "probe"
	u.detect_range = 400.0
	u.turn_rate = TURN_SNAP
	u.destination = origin + Vector2(3000.0, 0.0)
	_add(v, u)
	_see_all(v)

	v._capital_ai_step(u, 0.1, 0)
	eq("a probe with a clear lane stays in probe", u.ai_state, "probe")
	approx("…and steers at its waypoint", u.facing, 0.0)

	# A detected friendly flips the probe aggressive — it will NOT fall back
	# to probe after losing the contact.
	_add(v, _unit(7, 0, "frigate", u.position + Vector2(100.0, 0.0)))
	_see_all(v)
	v._capital_ai_step(u, 0.1, 0)
	eq("a detected friendly flips the probe to pursue", u.ai_state, "pursue")
	eq("…latching the target", u.target_id, 7)
	ok("…and marking it aggressive for good", u.is_aggressive)

	# Reaching the waypoint inside INTERCEPT_ESCAPE_DIST despawns the probe.
	_clear(v)
	var p2 = _unit(1, 1, "frigate", origin)
	p2.ai_state = "probe"
	p2.destination = origin + Vector2(TV.INTERCEPT_ESCAPE_DIST - 1.0, 0.0)
	# speed MUST stay >= 1.0: _capital_ai_step's first branch is the
	# `speed < 1.0` station arm, which returns before the ai_state match —
	# a stationary "probe" never evaluates its escape condition at all.
	p2.speed = 60.0
	_add(v, p2)
	_see_all(v)
	var before: int = v._intercept_escaped
	v._capital_ai_step(p2, 0.1, 0)
	ok("a probe that reaches its waypoint is erased", not (1 in v._units))
	eq("…and counts as an escape", v._intercept_escaped, before + 1)


func _test_capital_ai_ambush(v: Node) -> void:
	_clear(v)
	var origin := Vector2(5000.0, 5000.0)
	var nest := origin
	var a = _unit(1, 1, "destroyer", origin)
	a.ai_state = "ambush"
	a.detect_range = 100.0            # deliberately below the acquire floor
	a.patrol_center = nest
	a.patrol_radius = 120.0
	a.speed = 40.0
	var b = _unit(2, 1, "destroyer", origin + Vector2(50.0, 0.0))
	b.ai_state = "ambush"
	b.patrol_center = nest            # same nebula anchor
	_add(v, a)
	_add(v, b)
	# Inside SWEEP_AMBUSH_ACQUIRE (600) but outside the destroyer's own 100.
	_add(v, _unit(7, 0, "frigate", origin + Vector2(400.0, 0.0)))
	_see_all(v)

	v._capital_ai_step(a, 0.25, 0)
	approx("ambush orbits its anchor at delta * speed / 4000",
		a.patrol_angle, 0.25 * (40.0 / 4000.0))
	eq("the acquire floor is SWEEP_AMBUSH_ACQUIRE, not detect_range",
		a.ai_state, "pursue")
	eq("…and the trigger latches the contact", a.target_id, 7)
	ok("…and goes aggressive", a.is_aggressive)
	eq("every ambusher sharing the anchor springs in the same frame",
		b.ai_state, "pursue")
	eq("…onto the same target", b.target_id, 7)

	# Outside the floor nothing springs.
	_clear(v)
	var c = _unit(1, 1, "destroyer", origin)
	c.ai_state = "ambush"
	c.detect_range = 100.0
	c.patrol_center = nest
	_add(v, c)
	_add(v, _unit(7, 0, "frigate", origin + Vector2(700.0, 0.0)))
	_see_all(v)
	v._capital_ai_step(c, 0.1, 0)
	eq("beyond the floor the nest stays hidden", c.ai_state, "ambush")


func _test_capital_ai_carrier_drift_gate(v: Node) -> void:
	_clear(v)
	var origin := Vector2(8000.0, 8000.0)
	var carrier = _unit(1, 1, "carrier", origin)
	carrier.ai_state = "patrol"
	carrier.speed = 14.0
	carrier.accel = 8.0
	carrier.turn_rate = 0.3
	carrier.patrol_center = origin
	carrier.patrol_radius = 100.0
	_add(v, carrier)
	var threat = _unit(7, 0, "cruiser", origin + Vector2(800.0, 0.0))
	_add(v, threat)
	_see_all(v)

	# Standoff Drift only runs for unit_type "carrier" with enemy_team 0 —
	# it suppresses the state machine and pushes AWAY from the cluster.
	v._capital_ai_step(carrier, 0.5, 0)
	ok("the fleet carrier drifts away from the player cluster",
		carrier.position.x < origin.x)
	eq("…and the drift suppresses the patrol arm", carrier.ai_state, "patrol")
	eq("…clearing any target", carrier.target_id, -1)
	eq("…without advancing the patrol orbit", carrier.patrol_angle, 0.0)

	# A support_carrier is explicitly NOT eligible: same board, patrol runs.
	_clear(v)
	var sup = _unit(1, 1, "support_carrier", origin)
	sup.ai_state = "patrol"
	sup.speed = 17.6
	sup.patrol_center = origin
	sup.patrol_radius = 100.0
	sup.detect_range = 100.0
	_add(v, sup)
	_add(v, _unit(7, 0, "cruiser", origin + Vector2(800.0, 0.0)))
	_see_all(v)
	v._capital_ai_step(sup, 0.5, 0)
	ok("a support carrier does not drift — it patrols", sup.patrol_angle > 0.0)

	# And the drift is side-gated: enemy_team 1 (an NPC-ally carrier) skips it.
	_clear(v)
	var ally = _unit(1, 0, "carrier", origin)
	ally.is_npc_capital = true
	ally.ai_state = "patrol"
	ally.speed = 14.0
	ally.detect_range = 100.0
	ally.patrol_center = origin
	ally.patrol_radius = 100.0
	_add(v, ally)
	_add(v, _unit(7, 1, "cruiser", origin + Vector2(800.0, 0.0)))
	_see_all(v)
	v._capital_ai_step(ally, 0.5, 1)
	ok("drift is gated on enemy_team == 0", ally.patrol_angle > 0.0)


func _test_move_npc_capital(v: Node) -> void:
	_clear(v)
	var origin := Vector2(5000.0, 5000.0)
	var npc = _unit(1, 0, "cruiser", origin)
	npc.is_npc_capital = true
	npc.ai_state = "patrol"
	npc.detect_range = 400.0
	npc.patrol_center = origin
	_add(v, npc)
	# A team-0 unit in range must be ignored; the team-1 unit is the target.
	_add(v, _unit(5, 0, "frigate", origin + Vector2(50.0, 0.0)))
	_add(v, _unit(9, 1, "frigate", origin + Vector2(200.0, 0.0)))
	_see_all(v)

	v._move_npc_capital(npc, 0.1)
	eq("an NPC capital hunts team 1", npc.target_id, 9)
	eq("…via the shared capital state machine", npc.ai_state, "pursue")


# ---------------------------------------------------------------------------
# _move_enemy — the dispatch table
# ---------------------------------------------------------------------------

func _test_move_enemy_dispatch(v: Node) -> void:
	# Transport: fixed waypoint, never engages, despawns on arrival.
	_clear(v)
	var origin := Vector2(5000.0, 5000.0)
	var t = _unit(1, 1, "transport", origin)
	t.destination = origin + Vector2(0.0, 4000.0)
	t.turn_rate = TURN_SNAP
	_add(v, t)
	_add(v, _unit(7, 0, "frigate", origin + Vector2(50.0, 0.0)))
	_see_all(v)
	v._move_enemy(t, 0.1)
	approx("a transport steers at its jump-out, ignoring a point-blank threat",
		t.facing, PI / 2.0)

	t.position = t.destination + Vector2(70.0, 0.0)   # inside the 80 px ring
	var escaped_before: int = v._logistic_escaped
	v._move_enemy(t, 0.1)
	ok("a transport within 80 px of its destination despawns", not (1 in v._units))
	eq("…and is counted as escaped", v._logistic_escaped, escaped_before + 1)

	# STRIKE runner: overrides _capital_ai_step entirely.
	_clear(v)
	var runner = _unit(1, 1, "cruiser", origin)
	runner.is_primary_target = true
	runner.strike_runner = true
	runner.strike_jump_out = origin + Vector2(-4000.0, 0.0)
	runner.ai_state = "patrol"
	runner.patrol_center = origin
	runner.turn_rate = TURN_SNAP
	runner.detect_range = 4000.0
	_add(v, runner)
	_add(v, _unit(7, 0, "frigate", origin + Vector2(100.0, 0.0)))
	_see_all(v)
	v._move_enemy(runner, 0.1)
	approx("a strike runner flies the jump-out vector", runner.facing, PI)
	eq("…and never acquires", runner.target_id, -1)
	eq("…nor advances the patrol orbit", runner.patrol_angle, 0.0)

	# Carrier-class hulls tick the hangar and focus broker from _move_enemy
	# regardless of speed.
	_clear(v)
	var carrier = _unit(1, 1, "support_carrier", origin)
	carrier.launch_cooldown = 2.0
	carrier.focus_broker_cd = 2.0
	carrier.speed = 0.0
	carrier.ai_state = "patrol"
	_add(v, carrier)
	_see_all(v)
	v._move_enemy(carrier, 0.5)
	approx("a carrier-class hull ticks its launch cadence",
		carrier.launch_cooldown, 1.5)
	approx("…and its focus broker cadence", carrier.focus_broker_cd, 1.5)

	# A wing leader routes to _move_enemy_wing; a follower to _move_follower.
	# Observable split: the follower path early-returns on docked without
	# touching anything, and both are reached through _move_enemy.
	_clear(v)
	var leader = _wing_craft(1, 1, "FIGHTER", origin, -2, 0)
	leader.hull = 0.2                       # trips the RTB hull gate
	leader.parent_id = 50
	var follower = _wing_craft(2, 1, "FIGHTER", origin, -2, 1)
	follower.hull = 0.2
	follower.parent_id = 50
	var parent = _unit(50, 1, "carrier", origin + Vector2(900.0, 0.0))
	_add(v, parent)
	_add(v, leader)
	_add(v, follower)
	_see_all(v)
	v._move_enemy(leader, 0.1)
	eq("craft_idx 0 runs the wing state machine", leader.ai_state, "rtb")
	v._move_enemy(follower, 0.1)
	eq("craft_idx > 0 runs the follower path (no state machine)",
		follower.ai_state, "patrol")


# ---------------------------------------------------------------------------
# _tick_enemy_hangar — trigger ring, cadence, alpha-strike latch
# ---------------------------------------------------------------------------

func _hangar_wing(v: Node, parent_id: int, widx: int, type_key: String,
		base_id: int, pos: Vector2, n: int = 2) -> Array:
	var out: Array = []
	for i in n:
		var c = _wing_craft(base_id + i, 1, type_key, pos, widx, i)
		c.docked = true
		c.parent_id = parent_id
		_add(v, c)
		out.append(c)
	return out


func _test_tick_enemy_hangar(v: Node) -> void:
	_clear(v)
	var origin := Vector2(6000.0, 6000.0)
	var parent = _unit(50, 1, "support_carrier", origin)
	_add(v, parent)
	_hangar_wing(v, 50, -2, "FIGHTER", 100, origin)
	_see_all(v)

	# A dead parent is inert — not even the cooldown ticks.
	parent.hull = 0.0
	parent.launch_cooldown = 2.0
	v._tick_enemy_hangar(parent, 0.5)
	approx("a dead parent does not tick its cooldown", parent.launch_cooldown, 2.0)
	parent.hull = 1.0

	# Cooldown gates the launch, and never goes negative.
	v._tick_enemy_hangar(parent, 0.5)
	approx("the launch cooldown counts down", parent.launch_cooldown, 1.5)
	parent.launch_cooldown = 0.2
	v._tick_enemy_hangar(parent, 5.0)
	approx("…and clamps at zero", parent.launch_cooldown, 0.0)
	ok("nothing launched with no friendly in range",
		(v._units[100] as Object).docked)

	# Trigger ring is ENEMY_LAUNCH_TRIGGER_RANGE, inclusive.
	var probe = _unit(7, 0, "frigate", origin + Vector2(1500.0, 0.0))
	_add(v, probe)
	_see_all(v)
	parent.launch_cooldown = 0.0
	v._tick_enemy_hangar(parent, 0.0)
	ok("a friendly exactly on the 1500 px ring trips the trigger",
		not (v._units[100] as Object).docked)
	approx("…and the launch arms the interval",
		parent.launch_cooldown, TV.ENEMY_LAUNCH_INTERVAL)

	# A docked friendly does not trip the trigger.
	_clear(v)
	var p2 = _unit(50, 1, "support_carrier", origin)
	_add(v, p2)
	_hangar_wing(v, 50, -2, "FIGHTER", 100, origin)
	var sleeper = _unit(7, 0, "frigate", origin + Vector2(100.0, 0.0))
	sleeper.docked = true
	_add(v, sleeper)
	_see_all(v)
	v._tick_enemy_hangar(p2, 0.0)
	ok("a docked friendly does not trip the trigger",
		(v._units[100] as Object).docked)

	# Trickle: ONE wing per interval, even with two ready.
	_clear(v)
	var p3 = _unit(50, 1, "support_carrier", origin)
	_add(v, p3)
	_hangar_wing(v, 50, -2, "FIGHTER", 100, origin)
	_hangar_wing(v, 50, -3, "BOMBER", 200, origin)
	_add(v, _unit(7, 0, "frigate", origin + Vector2(100.0, 0.0)))
	_see_all(v)
	v._tick_enemy_hangar(p3, 0.0)
	ok("the trickle launches the first ready wing",
		not (v._units[100] as Object).docked)
	ok("…and only that one", (v._units[200] as Object).docked)
	ok("a support carrier never alpha-strikes", not p3.first_wave_fired)
	p3.launch_cooldown = 0.0
	v._tick_enemy_hangar(p3, 0.0)
	ok("the next interval launches the second", not (v._units[200] as Object).docked)

	# A leader still rearming (dock_timer > 0) is not ready.
	_clear(v)
	var p4 = _unit(50, 1, "support_carrier", origin)
	_add(v, p4)
	var w4: Array = _hangar_wing(v, 50, -2, "FIGHTER", 100, origin)
	(w4[0] as Object).dock_timer = 3.0
	_add(v, _unit(7, 0, "frigate", origin + Vector2(100.0, 0.0)))
	_see_all(v)
	v._tick_enemy_hangar(p4, 0.0)
	ok("a rearming wing is not launched", (v._units[100] as Object).docked)
	approx("…and the cooldown is left untouched so it retries next frame",
		p4.launch_cooldown, 0.0)

	# Fleet carrier: first trigger is the one-shot alpha strike.
	_clear(v)
	var fc = _unit(50, 1, "carrier", origin)
	_add(v, fc)
	_hangar_wing(v, 50, -2, "FIGHTER", 100, origin)
	_hangar_wing(v, 50, -3, "BOMBER", 200, origin)
	_add(v, _unit(7, 0, "frigate", origin + Vector2(100.0, 0.0)))
	_see_all(v)
	v._tick_enemy_hangar(fc, 0.0)
	ok("the fleet carrier's first trigger launches EVERY ready wing",
		not (v._units[100] as Object).docked and not (v._units[200] as Object).docked)
	ok("…and latches the one-shot", fc.first_wave_fired)
	approx("…falling back to the standard interval",
		fc.launch_cooldown, TV.ENEMY_LAUNCH_INTERVAL)


# ---------------------------------------------------------------------------
# _tick_enemy_focus — cadence, thresholds, hysteresis
# ---------------------------------------------------------------------------

# A parent carrier with `n` of its wings shooting `target_id`.
func _focus_board(v: Node, attackers_on: Dictionary) -> Variant:
	var origin := Vector2(7000.0, 7000.0)
	var parent = _unit(50, 1, "carrier", origin)
	_add(v, parent)
	var next_id := 100
	for tid in attackers_on.keys():
		for i in int(attackers_on[tid]):
			var a = _wing_craft(next_id, 1, "FIGHTER", origin, -2 - next_id, 0)
			a.parent_id = 50
			a.target_id = int(tid)
			_add(v, a)
			next_id += 1
	return parent


func _test_tick_enemy_focus(v: Node) -> void:
	_clear(v)
	var origin := Vector2(7000.0, 7000.0)
	# Two candidate player wings: id 7 (hull 0.5) and id 8 (hull 0.3).
	var w7 = _wing_craft(7, 0, "FIGHTER", origin + Vector2(100.0, 0.0), 0, 0)
	w7.hull = 0.5
	var w8 = _wing_craft(8, 0, "FIGHTER", origin + Vector2(150.0, 0.0), 1, 0)
	w8.hull = 0.3
	_add(v, w7)
	_add(v, w8)
	var parent = _focus_board(v, {7: 2, 8: 2})
	_see_all(v)

	# Cadence gate: a cooldown in flight means no evaluation at all.
	parent.focus_broker_cd = 1.0
	v._tick_enemy_focus(parent, 0.25)
	approx("the broker counts down at real time", parent.focus_broker_cd, 0.75)
	eq("…and does not evaluate while it is running", parent.focus_target_id, -1)

	# Cooldown expired → evaluate, then re-arm at FOCUS_BROKER_INTERVAL.
	parent.focus_broker_cd = 0.0
	v._tick_enemy_focus(parent, 0.0)
	eq("the broker picks the lowest-hull eligible target", parent.focus_target_id, 8)
	approx("…and re-arms the cadence",
		parent.focus_broker_cd, TV.FOCUS_BROKER_INTERVAL)
	approx("…stamping the hysteresis lock",
		parent.focus_locked_until, v._mission_time + TV.FOCUS_BROKER_LOCK)
	approx("…and pulsing the new pick for the renderer",
		(v._units[8] as Object).focus_pulse_until,
		v._mission_time + TV.FOCUS_PULSE_DURATION)

	# Hysteresis: inside the lock window the pick does not flip even when a
	# strictly better candidate appears.
	w8.hull = 0.65
	w7.hull = 0.05
	parent.focus_broker_cd = 0.0
	v._mission_time = 1.0
	v._tick_enemy_focus(parent, 0.0)
	eq("the lock window suppresses a flip", parent.focus_target_id, 8)

	# Past the lock the broker re-evaluates and flips.
	v._mission_time = parent.focus_locked_until + 0.01
	parent.focus_broker_cd = 0.0
	v._tick_enemy_focus(parent, 0.0)
	eq("past the lock the broker flips", parent.focus_target_id, 7)
	approx("…and stamps a fresh lock",
		parent.focus_locked_until, v._mission_time + TV.FOCUS_BROKER_LOCK)

	# Attacker threshold.
	_clear(v)
	v._mission_time = 0.0
	var lone = _wing_craft(7, 0, "FIGHTER", origin, 0, 0)
	lone.hull = 0.2
	_add(v, lone)
	var p2 = _focus_board(v, {7: 1})
	_see_all(v)
	v._tick_enemy_focus(p2, 0.0)
	eq("one attacker is below FOCUS_BROKER_MIN_ATTACKERS", p2.focus_target_id, -1)

	# Hull cap is exclusive: exactly FOCUS_BROKER_HULL_MAX is NOT eligible.
	_clear(v)
	var healthy = _wing_craft(7, 0, "FIGHTER", origin, 0, 0)
	healthy.hull = TV.FOCUS_BROKER_HULL_MAX
	_add(v, healthy)
	var p3 = _focus_board(v, {7: 3})
	_see_all(v)
	v._tick_enemy_focus(p3, 0.0)
	eq("a target exactly at the hull cap is skipped", p3.focus_target_id, -1)
	healthy.hull = TV.FOCUS_BROKER_HULL_MAX - 0.01
	p3.focus_broker_cd = 0.0
	v._tick_enemy_focus(p3, 0.0)
	eq("…and is eligible one hull point below it", p3.focus_target_id, 7)

	# A dead focus target is dropped, lock and all, before the cadence gate —
	# so it clears even while the broker cooldown is still running.
	healthy.hull = 0.0
	p3.focus_broker_cd = 1.0
	v._tick_enemy_focus(p3, 0.0)
	eq("a dead focus target is dropped", p3.focus_target_id, -1)
	approx("…along with its lock", p3.focus_locked_until, -1.0)

	# Same for a target that left _units entirely.
	healthy.hull = 1.0
	p3.focus_target_id = 7
	p3.focus_locked_until = 99.0
	v._units.erase(7)
	p3.focus_broker_cd = 1.0
	v._tick_enemy_focus(p3, 0.0)
	eq("a vanished focus target is dropped", p3.focus_target_id, -1)

	# Docked attackers / targets are not counted.
	_clear(v)
	var docked_tgt = _wing_craft(7, 0, "FIGHTER", origin, 0, 0)
	docked_tgt.hull = 0.2
	docked_tgt.docked = true
	_add(v, docked_tgt)
	var p4 = _focus_board(v, {7: 3})
	_see_all(v)
	v._tick_enemy_focus(p4, 0.0)
	eq("a docked target is never brokered", p4.focus_target_id, -1)

	# Only wings of THIS parent vote.
	_clear(v)
	var tgt5 = _wing_craft(7, 0, "FIGHTER", origin, 0, 0)
	tgt5.hull = 0.2
	_add(v, tgt5)
	var p5 = _focus_board(v, {7: 2})
	var stranger = _wing_craft(900, 1, "FIGHTER", origin, -900, 0)
	stranger.parent_id = 51          # a different carrier
	stranger.target_id = 7
	_add(v, stranger)
	var p6 = _unit(51, 1, "carrier", origin)
	_add(v, p6)
	_see_all(v)
	v._tick_enemy_focus(p6, 0.0)
	eq("one wing of its own is still below the threshold", p6.focus_target_id, -1)
	v._tick_enemy_focus(p5, 0.0)
	eq("…while the carrier with two of its own picks", p5.focus_target_id, 7)


# ---------------------------------------------------------------------------
# _launch_enemy_wing — the SimRandom-keyed scatter is sim state
# ---------------------------------------------------------------------------

func _test_launch_enemy_wing(v: Node) -> void:
	_clear(v)
	var origin := Vector2(9000.0, 9000.0)
	v._sim_tick = 1234
	var parent = _unit(50, 1, "carrier", origin)
	parent.facing = 0.0                       # fwd = +x, perp = +y
	_add(v, parent)
	var craft: Array = _hangar_wing(v, 50, -2, "FIGHTER", 100, Vector2.ZERO, 3)
	# A craft of a DIFFERENT wing must not come along.
	var outsider = _wing_craft(300, 1, "FIGHTER", Vector2.ZERO, -3, 0)
	outsider.docked = true
	outsider.parent_id = 50
	_add(v, outsider)
	# A dead craft of the same wing stays behind.
	var dead = _wing_craft(199, 1, "FIGHTER", Vector2.ZERO, -2, 3)
	dead.docked = true
	dead.hull = 0.0
	dead.parent_id = 50
	_add(v, dead)
	_see_all(v)

	for c in craft:
		c.missiles = 0
		c.ammo = 0
		c.torpedoes = 0
		c.max_missiles = 4
		c.max_ammo = 60
		c.max_torpedoes = 2
		c.target_id = 99
		c.ai_state = "engage"
		c.bomber_run_phase = 1
		c.hf_dive_armed = true
		c.extend_until = 5.0

	v._launch_enemy_wing(craft[0])

	# Replay the documented key chain with the real SimRandom. This is the
	# analogue of TestUnitFactory's rng.state replay: an added, dropped or
	# reordered draw moves these positions even though the scatter still
	# "looks random".
	var fwd := Vector2(cos(parent.facing), sin(parent.facing))
	var perp := Vector2(-fwd.y, fwd.x)
	var exact := true
	for c in craft:
		var elk: int = SimRand.mix([TV._SALT_ENEMY_LAUNCH, v._sim_tick, c.id])
		var foff: Vector2 = v._formation_offset(c.craft_idx)
		var want: Vector2 = parent.position \
			+ fwd * (SimRand.randf_range_key(elk, 40.0, 90.0) - foff.y) \
			+ perp * (SimRand.randf_range_key(SimRand.mix([elk, 1]), -50.0, 50.0) + foff.x)
		if c.position.distance_to(want) > 0.0005:
			exact = false
	ok("launch scatter replays exactly from (SALT_ENEMY_LAUNCH, sim_tick, craft id)",
		exact)

	var c0 = craft[0]
	ok("the whole flight undocks", not c0.docked and not (craft[1] as Object).docked)
	eq("…facing the parent's heading", c0.facing, parent.facing)
	eq("…from a standstill", c0.velocity, Vector2.ZERO)
	eq("…with no target", c0.target_id, -1)
	eq("…in patrol", c0.ai_state, "patrol")
	eq("…fully rearmed (missiles)", c0.missiles, 4)
	eq("…fully rearmed (ammo)", c0.ammo, 60)
	eq("…fully rearmed (torpedoes)", c0.torpedoes, 2)
	eq("…with the bombing-run phase reset", c0.bomber_run_phase, 0)
	ok("…the dive latch cleared", not c0.hf_dive_armed)
	approx("…and the extend window cleared", c0.extend_until, -1.0)
	ok("a craft of another wing stays docked", (v._units[300] as Object).docked)
	ok("a dead craft stays docked", (v._units[199] as Object).docked)

	# The key carries _sim_tick, so the same craft scatters differently on a
	# different tick.
	var p_tick: Vector2 = c0.position
	for c in craft:
		c.docked = true
	v._sim_tick = 1235
	v._launch_enemy_wing(craft[0])
	ok("the scatter moves with _sim_tick", c0.position != p_tick)

	# Split-S boost is unwound on relaunch.
	_clear(v)
	v._sim_tick = 7
	var p2 = _unit(50, 1, "carrier", origin)
	_add(v, p2)
	var boosted = _wing_craft(100, 1, "FIGHTER", Vector2.ZERO, -2, 0)
	boosted.docked = true
	boosted.parent_id = 50
	boosted.splits_until = 10.0
	boosted.speed_mul = 1.6
	boosted.turn_rate = 3.0 * TV.FIGHTER_SPLITS_TURN_MUL
	_add(v, boosted)
	_see_all(v)
	v._launch_enemy_wing(boosted)
	approx("relaunch drops an active Split-S boost", boosted.splits_until, -1.0)
	approx("…restoring speed_mul", boosted.speed_mul, 1.0)
	approx("…and the base turn rate", boosted.turn_rate, 3.0)

	# A dead parent aborts the launch entirely.
	_clear(v)
	var p3 = _unit(50, 1, "carrier", origin)
	p3.hull = 0.0
	_add(v, p3)
	var stuck = _wing_craft(100, 1, "FIGHTER", Vector2.ZERO, -2, 0)
	stuck.docked = true
	stuck.parent_id = 50
	_add(v, stuck)
	_see_all(v)
	v._launch_enemy_wing(stuck)
	ok("a dead parent launches nothing", stuck.docked)

	# An unknown parent_id is a no-op too.
	stuck.parent_id = 999
	v._launch_enemy_wing(stuck)
	ok("an unknown parent launches nothing", stuck.docked)


# ---------------------------------------------------------------------------
# _launch_enemy_alpha_strike — anchor resolution and the strike stamp
# ---------------------------------------------------------------------------

func _test_launch_enemy_alpha_strike(v: Node) -> void:
	_clear(v)
	var origin := Vector2(9000.0, 9000.0)
	var parent = _unit(50, 1, "carrier", origin)
	_add(v, parent)
	# Two player carriers — the NEAREST one is the anchor (multiplayer-safe).
	var far_carrier = _unit(60, 0, "carrier", origin + Vector2(3000.0, 0.0))
	far_carrier.is_carrier = true
	far_carrier.ai_controlled = false
	var near_carrier = _unit(61, 0, "carrier", origin + Vector2(900.0, 0.0))
	near_carrier.is_carrier = true
	near_carrier.ai_controlled = false
	_add(v, far_carrier)
	_add(v, near_carrier)
	_hangar_wing(v, 50, -2, "BOMBER", 100, Vector2.ZERO, 2)
	_hangar_wing(v, 50, -3, "HEAVY_FIGHTER", 200, Vector2.ZERO, 2)
	_hangar_wing(v, 50, -4, "FIGHTER", 300, Vector2.ZERO, 2)
	_see_all(v)

	v._launch_enemy_alpha_strike(parent)

	ok("every ready wing launches in the same frame",
		not (v._units[100] as Object).docked
		and not (v._units[200] as Object).docked
		and not (v._units[300] as Object).docked)
	eq("bombers are anchored on the nearest hostile carrier",
		(v._units[100] as Object).strike_target_id, 61)
	eq("…on the live target slot too",
		(v._units[100] as Object).target_id, 61)
	eq("…and the stamp fans out to every craft of the wing",
		(v._units[101] as Object).strike_target_id, 61)
	eq("heavy fighters are anchored the same way",
		(v._units[200] as Object).strike_target_id, 61)
	eq("fighters keep a flexible pick (no strike anchor)",
		(v._units[300] as Object).strike_target_id, -1)
	eq("…and no forced target", (v._units[300] as Object).target_id, -1)

	# Fallback: no hostile carrier → the nearest team-0 unit inside the
	# trigger ring. One outside the ring does not qualify.
	_clear(v)
	var p2 = _unit(50, 1, "carrier", origin)
	_add(v, p2)
	_add(v, _unit(70, 0, "frigate", origin + Vector2(1400.0, 0.0)))
	_add(v, _unit(71, 0, "frigate", origin + Vector2(1200.0, 0.0)))
	_hangar_wing(v, 50, -2, "BOMBER", 100, Vector2.ZERO, 1)
	_see_all(v)
	v._launch_enemy_alpha_strike(p2)
	eq("with no carrier the anchor is the nearest in-ring friendly",
		(v._units[100] as Object).strike_target_id, 71)

	# No anchor at all → launch, but no stamp.
	_clear(v)
	var p3 = _unit(50, 1, "carrier", origin)
	_add(v, p3)
	_hangar_wing(v, 50, -2, "BOMBER", 100, Vector2.ZERO, 1)
	_see_all(v)
	v._launch_enemy_alpha_strike(p3)
	ok("with nothing to anchor on the wing still launches",
		not (v._units[100] as Object).docked)
	eq("…but carries no strike anchor",
		(v._units[100] as Object).strike_target_id, -1)

	# An AI-controlled (NPC) carrier on the other side is NOT a valid anchor —
	# the gate is `not pc.ai_controlled`.
	_clear(v)
	var p4 = _unit(50, 1, "carrier", origin)
	_add(v, p4)
	var npc_carrier = _unit(60, 0, "carrier", origin + Vector2(200.0, 0.0))
	npc_carrier.is_carrier = true
	npc_carrier.ai_controlled = true
	_add(v, npc_carrier)
	_add(v, _unit(70, 0, "frigate", origin + Vector2(1000.0, 0.0)))
	_hangar_wing(v, 50, -2, "BOMBER", 100, Vector2.ZERO, 1)
	_see_all(v)
	v._launch_enemy_alpha_strike(p4)
	eq("an AI-controlled carrier is not an anchor; the fallback picks the nearest",
		(v._units[100] as Object).strike_target_id, 60)


# ---------------------------------------------------------------------------
# _move_enemy_wing — RTB checklist, target hygiene, lost contact
# ---------------------------------------------------------------------------

# A healthy enemy wing of two craft with a live parent, plus a visible player
# target. Returns [leader, parent, target].
func _wing_board(v: Node) -> Array:
	var origin := Vector2(4000.0, 4000.0)
	var parent = _unit(50, 1, "carrier", origin + Vector2(1200.0, 0.0))
	_add(v, parent)
	var leader = _wing_craft(100, 1, "FIGHTER", origin, -2, 0)
	leader.parent_id = 50
	leader.ammo = 50
	leader.weapons = [{"ordnance": "ammo"}]
	var wingman = _wing_craft(101, 1, "FIGHTER", origin + Vector2(20.0, 0.0), -2, 1)
	wingman.parent_id = 50
	_add(v, leader)
	_add(v, wingman)
	var tgt = _wing_craft(7, 0, "FIGHTER", origin + Vector2(300.0, 0.0), 0, 0)
	_add(v, tgt)
	_see_all(v)
	return [leader, parent, tgt]


func _test_move_enemy_wing_rtb_gates(v: Node) -> void:
	# Docked wings are inert.
	_clear(v)
	var b0: Array = _wing_board(v)
	(b0[0] as Object).docked = true
	(b0[0] as Object).hull = 0.1
	v._move_enemy_wing(b0[0], 0.1)
	eq("a docked wing is not ticked", (b0[0] as Object).ai_state, "patrol")

	# RTB_HULL_LOW — ENEMY_WING_RTB_HULL is inclusive.
	_clear(v)
	var b1: Array = _wing_board(v)
	(b1[0] as Object).hull = TV.ENEMY_WING_RTB_HULL
	v._move_enemy_wing(b1[0], 0.1)
	eq("hull exactly at ENEMY_WING_RTB_HULL triggers RTB",
		(b1[0] as Object).ai_state, "rtb")

	_clear(v)
	var b1b: Array = _wing_board(v)
	(b1b[0] as Object).hull = TV.ENEMY_WING_RTB_HULL + 0.01
	v._move_enemy_wing(b1b[0], 0.1)
	ok("…and one point above it does not",
		(b1b[0] as Object).ai_state != "rtb")

	# RTB_DRY — every ordnance counter spent.
	_clear(v)
	var b2: Array = _wing_board(v)
	(b2[0] as Object).ammo = 0
	v._move_enemy_wing(b2[0], 0.1)
	eq("a dry wing RTBs", (b2[0] as Object).ai_state, "rtb")

	# RTB_LAST_OF_WING — sole survivor, plus the one-shot chip latch.
	_clear(v)
	var b3: Array = _wing_board(v)
	(v._units[101] as Object).hull = 0.0
	_see_all(v)
	v._move_enemy_wing(b3[0], 0.1)
	eq("the sole survivor of a wing RTBs", (b3[0] as Object).ai_state, "rtb")
	ok("…and latches the kill-confirm chip",
		(b3[0] as Object).wing_broken_chip_seen)

	# RTB_OUTNUMBERED — >= 3 attackers AND hull < 0.55.
	_clear(v)
	var b4: Array = _wing_board(v)
	for i in 3:
		var hunter = _unit(200 + i, 0, "FIGHTER", Vector2(4000.0, 4000.0))
		hunter.target_id = (b4[0] as Object).id
		_add(v, hunter)
	_see_all(v)
	(b4[0] as Object).hull = 0.54
	v._move_enemy_wing(b4[0], 0.1)
	eq("three attackers under 0.55 hull triggers RTB",
		(b4[0] as Object).ai_state, "rtb")

	_clear(v)
	var b4b: Array = _wing_board(v)
	for i in 3:
		var hunter2 = _unit(200 + i, 0, "FIGHTER", Vector2(4000.0, 4000.0))
		hunter2.target_id = (b4b[0] as Object).id
		_add(v, hunter2)
	_see_all(v)
	(b4b[0] as Object).hull = 0.55
	v._move_enemy_wing(b4b[0], 0.1)
	ok("…but exactly 0.55 hull does not (strict <)",
		(b4b[0] as Object).ai_state != "rtb")

	# RTB_PARENT_RECALL — parent hull below 0.40.
	_clear(v)
	var b5: Array = _wing_board(v)
	(b5[1] as Object).hull = 0.39
	v._move_enemy_wing(b5[0], 0.1)
	eq("a panicking parent recalls its wings", (b5[0] as Object).ai_state, "rtb")

	_clear(v)
	var b5b: Array = _wing_board(v)
	(b5b[1] as Object).hull = 0.40
	v._move_enemy_wing(b5b[0], 0.1)
	ok("…at exactly 0.40 it does not",
		(b5b[0] as Object).ai_state != "rtb")

	# Feral wings never RTB — the gate requires a live parent.
	_clear(v)
	var b6: Array = _wing_board(v)
	(b6[1] as Object).hull = 0.0
	(b6[0] as Object).hull = 0.1
	_see_all(v)
	v._move_enemy_wing(b6[0], 0.1)
	ok("a wing with a dead parent fights on instead of RTBing",
		(b6[0] as Object).ai_state != "rtb")


func _test_move_enemy_wing_target_drop(v: Node) -> void:
	_clear(v)
	var b: Array = _wing_board(v)
	var leader = b[0]
	var tgt = b[2]
	leader.target_id = 7
	leader.strike_target_id = 7

	tgt.hull = 0.0
	_see_all(v)
	v._move_enemy_wing(leader, 0.1)
	eq("a dead target is dropped", leader.target_id, -1)
	eq("…along with the strike anchor", leader.strike_target_id, -1)

	_clear(v)
	var b2: Array = _wing_board(v)
	(b2[0] as Object).target_id = 7
	(b2[2] as Object).docked = true
	_see_all(v)
	v._move_enemy_wing(b2[0], 0.1)
	eq("a docked target is dropped", (b2[0] as Object).target_id, -1)

	# With a live visible target the wing acquires one when it has none.
	_clear(v)
	var b3: Array = _wing_board(v)
	(b3[0] as Object).detect_range = 1000.0
	(b3[0] as Object).target_id = -1
	v._move_enemy_wing(b3[0], 0.1)
	eq("an idle wing acquires through _pick_enemy_wing_target",
		(b3[0] as Object).target_id, 7)


func _test_move_enemy_wing_lost_contact(v: Node) -> void:
	_clear(v)
	var b: Array = _wing_board(v)
	var leader = b[0]
	leader.detect_range = 1000.0
	leader.target_id = 7
	# Target alive but invisible to the enemy side.
	v._visible_friendly_ids.erase(7)
	v._vis_units_by_team[1] = []

	v._move_enemy_wing(leader, 0.1)
	approx("losing sensor stamps the lost-contact countdown",
		leader.lost_contact_until, v._mission_time + TV.LOST_CONTACT_TIMEOUT)
	approx("…and compresses the formation for the same window",
		leader.formation_compress_until, v._mission_time + TV.LOST_CONTACT_TIMEOUT)
	ok("…firing the chip once per parent wave",
		(b[1] as Object).lost_contact_chip_seen)
	eq("…while holding the target through the window", leader.target_id, 7)

	# Reacquiring clears both timers.
	_see_all(v)
	v._move_enemy_wing(leader, 0.1)
	approx("reacquiring clears the countdown", leader.lost_contact_until, -1.0)
	approx("…and the compression", leader.formation_compress_until, -1.0)

	# Expiry drops the target and the strike anchor.
	leader.target_id = 7
	leader.strike_target_id = 7
	v._visible_friendly_ids.erase(7)
	v._vis_units_by_team[1] = []
	v._move_enemy_wing(leader, 0.1)
	v._mission_time = leader.lost_contact_until
	v._move_enemy_wing(leader, 0.1)
	eq("on expiry the target is dropped", leader.target_id, -1)
	eq("…and so is the strike anchor", leader.strike_target_id, -1)
	approx("…resetting the countdown", leader.lost_contact_until, -1.0)


# ---------------------------------------------------------------------------
# _pick_enemy_wing_target — eligibility gate and the ordering it inherits
# ---------------------------------------------------------------------------

func _test_pick_enemy_wing_target(v: Node) -> void:
	_clear(v)
	var origin := Vector2(3000.0, 3000.0)
	var wing = _wing_craft(100, 1, "HEAVY_FIGHTER", origin, -2, 0)
	wing.detect_range = 1000.0
	_add(v, wing)

	# Class gate: only wings, carriers, NPC capitals and stations qualify.
	var transport = _unit(7, 0, "transport", origin + Vector2(100.0, 0.0))
	_add(v, transport)
	_see_all(v)
	eq("a plain transport is not an eligible target",
		v._pick_enemy_wing_target(wing), null)

	var station = _unit(8, 0, "station", origin + Vector2(200.0, 0.0))
	station.is_station = true
	_add(v, station)
	_see_all(v)
	eq("a station is eligible", v._pick_enemy_wing_target(wing).id, 8)

	# Range gate.
	station.position = origin + Vector2(1001.0, 0.0)
	_see_all(v)
	eq("outside detect_range nothing is picked",
		v._pick_enemy_wing_target(wing), null)

	# Fog gate: a unit that is not in the enemy's visibility array is invisible
	# even when it is right there.
	station.position = origin + Vector2(200.0, 0.0)
	_see_all(v)
	v._vis_units_by_team[1] = []
	eq("fog is authoritative — an unseen unit cannot be targeted",
		v._pick_enemy_wing_target(wing), null)

	# Cloak gate.
	_see_all(v)
	v._mission_time = 10.0
	station.cloak_until = 20.0
	station.cloak_decloak_until = 0.0
	eq("a cloaked unit is skipped", v._pick_enemy_wing_target(wing), null)
	station.cloak_decloak_until = 20.0
	eq("…but a decloaked-on-fire one is not",
		v._pick_enemy_wing_target(wing).id, 8)
	station.cloak_until = -1.0
	station.cloak_decloak_until = 0.0
	v._mission_time = 0.0

	# Tie-break: two identical candidates at the same distance and the same
	# score. The compare is a strict <, so the FIRST in _vis_units_for order —
	# which is _units insertion order — wins.
	_clear(v)
	var w2 = _wing_craft(100, 1, "HEAVY_FIGHTER", origin, -2, 0)
	w2.detect_range = 1000.0
	_add(v, w2)
	_add(v, _wing_craft(31, 0, "FIGHTER", origin + Vector2(300.0, 0.0), 0, 0))
	_add(v, _wing_craft(30, 0, "FIGHTER", origin + Vector2(-300.0, 0.0), 1, 0))
	_see_all(v)
	eq("an exact tie goes to the earlier _units insertion",
		v._pick_enemy_wing_target(w2).id, 31)

	# Reverse the insertion order; the pick follows it, not the id.
	_clear(v)
	var w3 = _wing_craft(100, 1, "HEAVY_FIGHTER", origin, -2, 0)
	w3.detect_range = 1000.0
	_add(v, w3)
	_add(v, _wing_craft(30, 0, "FIGHTER", origin + Vector2(-300.0, 0.0), 1, 0))
	_add(v, _wing_craft(31, 0, "FIGHTER", origin + Vector2(300.0, 0.0), 0, 0))
	_see_all(v)
	eq("…so reversing the insertion reverses the pick",
		v._pick_enemy_wing_target(w3).id, 30)

	# CHARACTERISED QUIRK, flagged in the report: the running best starts at
	# dr2 + 1 while scores are base_d2 * weight. A de-weighted class (weight
	# > 1) can therefore pass the detect-range gate and still be rejected for
	# scoring above the cap — the weight shrinks the effective detect range
	# instead of only re-ordering. A RECON wing scores other wings at 6.0, so
	# anything past detect_range / sqrt(6) is unreachable.
	_clear(v)
	var recon = _wing_craft(100, 1, "RECON", origin, -2, 0)
	recon.detect_range = 1000.0
	_add(v, recon)
	_add(v, _wing_craft(30, 0, "FIGHTER", origin + Vector2(900.0, 0.0), 0, 0))
	_see_all(v)
	eq("a RECON wing cannot reach a de-weighted target at 0.9x detect_range",
		v._pick_enemy_wing_target(recon), null)
	(v._units[30] as Object).position = origin + Vector2(300.0, 0.0)
	_see_all(v)
	ok("…but picks the same target well inside detect_range / sqrt(6)",
		v._pick_enemy_wing_target(recon) != null)


# ---------------------------------------------------------------------------
# _visible_to — the team-symmetric fog query
# ---------------------------------------------------------------------------

func _test_visible_to(v: Node) -> void:
	_clear(v)
	var friendly = _wing_craft(1, 0, "FIGHTER", Vector2.ZERO, 0, 0)
	var enemy = _wing_craft(2, 1, "FIGHTER", Vector2.ZERO, -2, 0)
	ok("a team-0 caller gets the player's view of enemies",
		is_same(v._visible_to(friendly), v._visible_enemy_ids))
	ok("a team-1 caller gets the mirror",
		is_same(v._visible_to(enemy), v._visible_friendly_ids))


# ---------------------------------------------------------------------------
# _target_score — the cross-module contract TacticalBotController scores on
# ---------------------------------------------------------------------------

# score / base_d2, i.e. the multiplier the scorer applied.
func _mul(v: Node, wing, candidate) -> float:
	return v._target_score(wing, candidate, 1000.0) / 1000.0


func _test_target_score(v: Node) -> void:
	_clear(v)
	var origin := Vector2(2000.0, 2000.0)

	var fleet_carrier = _unit(10, 0, "carrier", origin)
	fleet_carrier.is_carrier = true
	var sup_carrier = _unit(11, 0, "support_carrier", origin)
	sup_carrier.is_carrier = true
	var cruiser = _unit(12, 0, "cruiser", origin)
	cruiser.is_npc_capital = true
	var destroyer = _unit(13, 0, "destroyer", origin)
	destroyer.is_npc_capital = true
	var frigate = _unit(14, 0, "frigate", origin)
	frigate.is_npc_capital = true
	var smallcraft = _wing_craft(15, 0, "FIGHTER", origin, 0, 0)
	var transport = _unit(16, 0, "transport", origin)
	for u in [fleet_carrier, sup_carrier, cruiser, destroyer, frigate,
			smallcraft, transport]:
		_add(v, u)

	# BOMBER — the heavy-capital ladder, floored at 0.40.
	var bomber = _wing_craft(100, 1, "BOMBER", origin, -2, 0)
	_add(v, bomber)
	approx("bomber vs fleet carrier is floored at 0.40",
		_mul(v, bomber, fleet_carrier), 0.40)
	approx("bomber vs support carrier is floored at 0.40",
		_mul(v, bomber, sup_carrier), 0.40)
	approx("bomber vs cruiser is floored at 0.40",
		_mul(v, bomber, cruiser), 0.40)
	approx("bomber vs destroyer keeps 0.55", _mul(v, bomber, destroyer), 0.55)
	approx("bomber vs frigate keeps 0.85", _mul(v, bomber, frigate), 0.85)
	approx("bomber vs small craft is 1.0", _mul(v, bomber, smallcraft), 1.0)

	# RECON — capital prey only.
	var recon = _wing_craft(101, 1, "RECON", origin, -3, 0)
	_add(v, recon)
	approx("recon de-weights wings by 6.0", _mul(v, recon, smallcraft), 6.0)
	approx("recon de-weights non-capitals by 3.0", _mul(v, recon, transport), 3.0)
	approx("recon scores a healthy capital at 1.0",
		_mul(v, recon, fleet_carrier), 1.0)
	fleet_carrier.hull = 0.59
	approx("…and halves it below 0.6 hull", _mul(v, recon, fleet_carrier), 0.5)
	fleet_carrier.hull = 0.6
	approx("…with the threshold exclusive at exactly 0.6",
		_mul(v, recon, fleet_carrier), 1.0)
	fleet_carrier.hull = 1.0

	# FIGHTER — Wingman Cover.
	var fighter = _wing_craft(102, 1, "FIGHTER", origin, -4, 0)
	_add(v, fighter)
	approx("fighter prefers wings at 0.5", _mul(v, fighter, smallcraft), 0.5)
	approx("fighter scores capitals at 1.0", _mul(v, fighter, fleet_carrier), 1.0)
	# The candidate shooting a protectee on the fighter's OWN side gets 0.45x.
	var protectee = _wing_craft(103, 1, "BOMBER", origin, -5, 0)
	_add(v, protectee)
	smallcraft.target_id = 103
	approx("a wing shooting our bomber is weighted 0.5 * 0.45",
		_mul(v, fighter, smallcraft), 0.225)
	# A SCOUT / HEAVY_FIGHTER / capital counts too; a plain FIGHTER does not.
	var plain = _wing_craft(104, 1, "FIGHTER", origin, -6, 0)
	_add(v, plain)
	smallcraft.target_id = 104
	approx("…but a wing shooting a plain fighter is not covered",
		_mul(v, fighter, smallcraft), 0.5)
	smallcraft.target_id = -1

	# Default arm (HEAVY_FIGHTER and anything unlisted).
	var hf = _wing_craft(105, 1, "HEAVY_FIGHTER", origin, -7, 0)
	_add(v, hf)
	approx("the default arm prefers wings at 0.5", _mul(v, hf, smallcraft), 0.5)
	approx("…and scores capitals at 1.0", _mul(v, hf, fleet_carrier), 1.0)

	# Focus broker — a soft multiplier across every arm, team-1 wings only.
	var parent = _unit(50, 1, "carrier", origin)
	parent.focus_target_id = smallcraft.id
	_add(v, parent)
	hf.parent_id = 50
	approx("the focus pick gets FOCUS_BROKER_WEIGHT on top",
		_mul(v, hf, smallcraft), 0.5 * TV.FOCUS_BROKER_WEIGHT)
	approx("…and a non-focus candidate is untouched",
		_mul(v, hf, fleet_carrier), 1.0)
	bomber.parent_id = 50
	approx("…it stacks with the bomber ladder too",
		_mul(v, bomber, destroyer), 0.55)
	parent.focus_target_id = destroyer.id
	approx("…multiplying the laddered weight",
		_mul(v, bomber, destroyer), 0.55 * TV.FOCUS_BROKER_WEIGHT)

	# Side gate: a team-0 wing never reads the broker, even with a parent id
	# that happens to resolve.
	var player_hf = _wing_craft(106, 0, "HEAVY_FIGHTER", origin, 2, 0)
	player_hf.parent_id = 50
	_add(v, player_hf)
	parent.focus_target_id = fleet_carrier.id
	approx("a team-0 wing ignores the enemy focus broker",
		_mul(v, player_hf, fleet_carrier), 1.0)


# ---------------------------------------------------------------------------
# _bomber_target_weight / _bomber_pick_capital
# ---------------------------------------------------------------------------

func _test_bomber_target_weight(v: Node) -> void:
	_clear(v)
	var origin := Vector2.ZERO

	var fleet = _unit(1, 1, "carrier", origin)
	fleet.is_carrier = true
	approx("fleet carrier 0.20", v._bomber_target_weight(fleet), 0.20)

	var sup = _unit(2, 1, "support_carrier", origin)
	sup.is_carrier = true
	approx("support carrier 0.25", v._bomber_target_weight(sup), 0.25)

	# A carrier-flagged hull of any OTHER type also falls to the 0.25 arm.
	var odd = _unit(3, 1, "cruiser", origin)
	odd.is_carrier = true
	approx("any other is_carrier hull also reads 0.25",
		v._bomber_target_weight(odd), 0.25)

	# Lower- and upper-case keys both resolve (enemy hulls vs player capitals).
	approx("cruiser 0.35", v._bomber_target_weight(_unit(4, 1, "cruiser", origin)), 0.35)
	approx("CRUISER 0.35", v._bomber_target_weight(_unit(5, 0, "CRUISER", origin)), 0.35)
	approx("destroyer 0.55", v._bomber_target_weight(_unit(6, 1, "destroyer", origin)), 0.55)
	approx("DESTROYER 0.55", v._bomber_target_weight(_unit(7, 0, "DESTROYER", origin)), 0.55)
	approx("frigate 0.85", v._bomber_target_weight(_unit(8, 1, "frigate", origin)), 0.85)
	approx("FRIGATE 0.85", v._bomber_target_weight(_unit(9, 0, "FRIGATE", origin)), 0.85)
	approx("anything else 1.0", v._bomber_target_weight(_unit(10, 0, "FIGHTER", origin)), 1.0)


func _test_bomber_pick_capital(v: Node) -> void:
	_clear(v)
	var from := Vector2(1000.0, 1000.0)

	# A frigate at 300 scores 300² * 0.85 = 76_500; a cruiser at 400 scores
	# 400² * 0.35 = 56_000 — the heavier hull wins despite being further out.
	var frigate = _unit(1, 1, "frigate", from + Vector2(300.0, 0.0))
	var cruiser = _unit(2, 1, "cruiser", from + Vector2(400.0, 0.0))
	_add(v, frigate)
	_add(v, cruiser)
	_see_all(v)
	eq("the heavier capital wins over the closer light one",
		v._bomber_pick_capital(from, 0).id, 2)

	# Push the cruiser far enough out and distance takes over.
	cruiser.position = from + Vector2(900.0, 0.0)
	_see_all(v)
	eq("…until distance dominates", v._bomber_pick_capital(from, 0).id, 1)

	# Non-capitals (weight 1.0) are excluded entirely, however close.
	_clear(v)
	_add(v, _wing_craft(3, 1, "FIGHTER", from + Vector2(10.0, 0.0), -2, 0))
	_see_all(v)
	eq("small craft are never a bomber capital pick",
		v._bomber_pick_capital(from, 0), null)

	# Fog-gated: an invisible capital is not a candidate.
	_clear(v)
	_add(v, _unit(1, 1, "cruiser", from + Vector2(100.0, 0.0)))
	_see_all(v)
	v._vis_units_by_team[0] = []
	eq("an unseen capital is not pickable", v._bomber_pick_capital(from, 0), null)

	# Side argument: team 1 reads the enemy's visibility array.
	_clear(v)
	var ally = _unit(1, 0, "cruiser", from + Vector2(100.0, 0.0))
	ally.is_npc_capital = true
	_add(v, ally)
	_see_all(v)
	eq("team 0 sees nothing of its own side", v._bomber_pick_capital(from, 0), null)
	eq("…while team 1 sees the NPC capital", v._bomber_pick_capital(from, 1).id, 1)


# ---------------------------------------------------------------------------
# _enemy_wing_rtb / _enemy_wing_loiter
# ---------------------------------------------------------------------------

func _test_enemy_wing_rtb(v: Node) -> void:
	_clear(v)
	var origin := Vector2(4000.0, 4000.0)
	var parent = _unit(50, 1, "carrier", origin)
	_add(v, parent)
	var wing = _wing_craft(100, 1, "FIGHTER", origin + Vector2(39.0, 0.0), -2, 0)
	wing.parent_id = 50
	wing.ai_state = "rtb"
	wing.hull = 0.5
	_add(v, wing)
	_see_all(v)

	# Inside the 40 px dock ring → dock, with the shared rearm/repair formula.
	v._enemy_wing_rtb(wing, 0.1)
	ok("a wing inside the dock ring docks", wing.docked)
	approx("…for REARM_TIME + damage * REPAIR_TIME_SCALE",
		wing.dock_timer, TV.REARM_TIME + 0.5 * TV.REPAIR_TIME_SCALE)
	approx("…recording the total for the progress bar",
		wing.dock_total, wing.dock_timer)
	approx("…and a repair rate that heals exactly the damage taken",
		wing.repair_rate * wing.dock_timer, 0.5)

	# Outside the ring → steer home.
	_clear(v)
	var p2 = _unit(50, 1, "carrier", origin)
	_add(v, p2)
	var w2 = _wing_craft(100, 1, "FIGHTER", origin + Vector2(0.0, -600.0), -2, 0)
	w2.parent_id = 50
	w2.ai_state = "rtb"
	w2.turn_rate = TURN_SNAP
	_add(v, w2)
	_see_all(v)
	v._enemy_wing_rtb(w2, 0.1)
	ok("…otherwise it steers home", not w2.docked)
	approx("…pointing at the parent", w2.facing, PI / 2.0)

	# Parent dead or gone → feral: parent_id cleared, back to patrol.
	p2.hull = 0.0
	v._enemy_wing_rtb(w2, 0.1)
	eq("a dead parent sends the wing feral", w2.parent_id, -1)
	eq("…back onto patrol", w2.ai_state, "patrol")

	w2.parent_id = 999
	w2.ai_state = "rtb"
	v._enemy_wing_rtb(w2, 0.1)
	eq("an unknown parent does the same", w2.parent_id, -1)
	eq("…back onto patrol", w2.ai_state, "patrol")


func _test_enemy_wing_loiter(v: Node) -> void:
	_clear(v)
	var origin := Vector2(4000.0, 4000.0)
	var parent = _unit(50, 1, "carrier", origin)
	_add(v, parent)
	# patrol_angle is advanced BEFORE the destination is built, so pre-seeding
	# -0.6*delta lands the orbit phase exactly on 0 and the loiter point on
	# parent + (radius, 0).
	var wing = _wing_craft(100, 1, "FIGHTER", origin + Vector2(0.0, 900.0), -2, 0)
	wing.parent_id = 50
	wing.patrol_angle = -0.6 * 0.5
	wing.turn_rate = TURN_SNAP
	_add(v, wing)
	_see_all(v)

	v._enemy_wing_loiter(wing, 0.5)
	approx("the loiter orbit advances at 0.6 rad/s", wing.patrol_angle, 0.0)
	var dest := origin + Vector2(280.0, 0.0)
	approx("…around the parent at a 280 px radius",
		wing.facing, (dest - Vector2(origin.x, origin.y + 900.0)).angle())

	# Feral: the orbit centre is the wing's own position.
	_clear(v)
	var feral = _wing_craft(100, 1, "FIGHTER", origin, -2, 0)
	feral.parent_id = -1
	feral.patrol_angle = -0.6 * 0.5
	feral.turn_rate = TURN_SNAP
	_add(v, feral)
	_see_all(v)
	v._enemy_wing_loiter(feral, 0.5)
	approx("a feral wing orbits its own position", feral.facing, 0.0)


# ---------------------------------------------------------------------------
# _move_follower / _follower_pick_target
# ---------------------------------------------------------------------------

func _test_move_follower(v: Node) -> void:
	# Docked followers are inert.
	_clear(v)
	var origin := Vector2(5000.0, 5000.0)
	var parent = _unit(50, 1, "carrier", origin + Vector2(2000.0, 0.0))
	_add(v, parent)
	var leader = _wing_craft(100, 1, "FIGHTER", origin, -2, 0)
	leader.parent_id = 50
	var follower = _wing_craft(101, 1, "FIGHTER", origin + Vector2(500.0, 0.0), -2, 1)
	follower.parent_id = 50
	follower.docked = true
	_add(v, leader)
	_add(v, follower)
	_see_all(v)
	var held: Vector2 = follower.position
	v._move_follower(follower, 0.1)
	eq("a docked follower is inert", follower.position, held)

	# Formation slot — leader-local (perp * x - fwd * y), the same basis the
	# renderer uses. Leader faces +x, so fwd = (1,0) and perp = (0,1).
	follower.docked = false
	follower.turn_rate = TURN_SNAP
	leader.facing = 0.0
	leader.position = origin
	follower.position = origin + Vector2(900.0, 0.0)
	v._vis_units_by_team[1] = []      # nothing to engage
	v._move_follower(follower, 0.1)
	var foff: Vector2 = v._formation_offset(1)
	var slot: Vector2 = leader.position + Vector2(0.0, 1.0) * foff.x - Vector2(1.0, 0.0) * foff.y
	approx("a follower flies its leader-local formation slot",
		follower.facing, (slot - (origin + Vector2(900.0, 0.0))).angle())

	# Lost-contact compression scales the slot by 0.55.
	follower.position = origin + Vector2(900.0, 0.0)
	v._mission_time = 0.0
	leader.formation_compress_until = 10.0
	v._move_follower(follower, 0.1)
	var tight: Vector2 = leader.position + Vector2(0.0, 1.0) * (foff.x * 0.55) \
		- Vector2(1.0, 0.0) * (foff.y * 0.55)
	approx("…compressed to 0.55 while the leader has lost contact",
		follower.facing, (tight - (origin + Vector2(900.0, 0.0))).angle())
	leader.formation_compress_until = -1.0

	# Leader in RTB → the follower docks itself at the parent.
	_clear(v)
	var p2 = _unit(50, 1, "carrier", origin)
	_add(v, p2)
	var l2 = _wing_craft(100, 1, "FIGHTER", origin, -2, 0)
	l2.parent_id = 50
	l2.ai_state = "rtb"
	var f2 = _wing_craft(101, 1, "FIGHTER", origin + Vector2(39.0, 0.0), -2, 1)
	f2.parent_id = 50
	f2.hull = 0.75
	_add(v, l2)
	_add(v, f2)
	_see_all(v)
	v._move_follower(f2, 0.1)
	ok("a follower of an RTBing leader docks on arrival", f2.docked)
	approx("…on the shared rearm/repair clock",
		f2.dock_timer, TV.REARM_TIME + 0.25 * TV.REPAIR_TIME_SCALE)

	# …and steers home when it is still out.
	_clear(v)
	var p3 = _unit(50, 1, "carrier", origin)
	_add(v, p3)
	var l3 = _wing_craft(100, 1, "FIGHTER", origin + Vector2(600.0, 0.0), -2, 0)
	l3.parent_id = 50
	l3.ai_state = "rtb"
	var f3 = _wing_craft(101, 1, "FIGHTER", origin + Vector2(0.0, 600.0), -2, 1)
	f3.parent_id = 50
	f3.turn_rate = TURN_SNAP
	_add(v, l3)
	_add(v, f3)
	_see_all(v)
	v._move_follower(f3, 0.1)
	ok("…and steers for the parent while still out", not f3.docked)
	approx("…pointing at it", f3.facing, -PI / 2.0)

	# No live leader at all → the follower runs the LEADER path. Observable:
	# the RTB state machine fires on it, which the follower path never does.
	_clear(v)
	var p4 = _unit(50, 1, "carrier", origin)
	_add(v, p4)
	var orphan = _wing_craft(101, 1, "FIGHTER", origin + Vector2(500.0, 0.0), -2, 1)
	orphan.parent_id = 50
	orphan.hull = 0.1
	_add(v, orphan)
	_see_all(v)
	v._move_follower(orphan, 0.1)
	eq("a leaderless follower is promoted and runs the leader path",
		orphan.ai_state, "rtb")
	eq("…taking craft_idx 0 with it", orphan.craft_idx, 0)


func _test_follower_pick_target(v: Node) -> void:
	_clear(v)
	var origin := Vector2(5000.0, 5000.0)
	var leader = _wing_craft(100, 1, "FIGHTER", origin, -2, 0)
	leader.detect_range = 1000.0
	var follower = _wing_craft(101, 1, "FIGHTER", origin, -2, 1)
	follower.detect_range = 1000.0
	_add(v, leader)
	_add(v, follower)
	var near_tgt = _wing_craft(7, 0, "FIGHTER", origin + Vector2(200.0, 0.0), 0, 0)
	var other = _wing_craft(8, 0, "FIGHTER", origin + Vector2(100.0, 0.0), 1, 0)
	_add(v, near_tgt)
	_add(v, other)
	_see_all(v)

	# The leader's target is inherited even when it is not the closest.
	leader.target_id = 7
	eq("a follower inherits the leader's target", v._follower_pick_target(follower, leader).id, 7)

	# Fog gate: the leader may hold a target the enemy side can no longer see
	# (lost-contact window). Followers do not inherit it.
	v._visible_friendly_ids.erase(7)
	var pick = v._follower_pick_target(follower, leader)
	ok("an unseen leader target is not inherited", pick == null or pick.id != 7)
	v._visible_friendly_ids[7] = true

	# Range gate on the follower's own detect_range.
	near_tgt.position = origin + Vector2(1500.0, 0.0)
	_see_all(v)
	var pick2 = v._follower_pick_target(follower, leader)
	ok("a leader target outside the follower's detect range is not inherited",
		pick2 == null or pick2.id != 7)
	eq("…and the follower falls back to its own scored pick", pick2.id, 8)

	# A dead leader target is not inherited.
	near_tgt.position = origin + Vector2(200.0, 0.0)
	near_tgt.hull = 0.0
	_see_all(v)
	var pick3 = v._follower_pick_target(follower, leader)
	eq("a dead leader target falls through to the scored pick", pick3.id, 8)
	near_tgt.hull = 1.0

	# With nothing visible at all the follower picks nothing.
	_see_all(v)
	v._vis_units_by_team[1] = []
	leader.target_id = -1
	eq("an empty board yields no target",
		v._follower_pick_target(follower, leader), null)
