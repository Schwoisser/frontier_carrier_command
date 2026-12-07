extends "res://tests/TestBase.gd"

# Determinism + first-slice behaviour tests for the tactical bot controller
# (scripts/sim/TacticalBotController.gd, M4 first slice).
#
# The controller is PURE and duck-typed — it reads only canonical sim fields off
# unit objects (id / team / owner_peer_id / hull / position / is_carrier / is_wing
# / docked / wing_idx / order / dock_timer / waypoints). These tests stand up a
# scene-free fake unit world and assert:
#   1. determinism — same sim state + same key → identical command list,
#   2. a bot carrier with a ready docked reserve wing emits LAUNCH_WING,
#   3. an airborne bot wing with an enemy on the board emits SET_ORDER ATTACK,
#   4. the carrier gets an ADD_WAYPOINT toward the enemy centroid,
#   5. no bot owners → empty command list (SP no-op),
#   6. the cadence gate is deterministic on the sim tick,
#   7. CARRIER_JUMP toward a far enemy when the drive is ready (not while
#      channeling / cooling down / already close).

const Controller = preload("res://scripts/sim/TacticalBotController.gd")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")


func _init() -> void:
	super("TacticalBotController")


# Minimal duck-typed unit. Mirrors the TUnit fields the controller reads.
class FakeUnit:
	var id: int = 0
	var team: int = 0
	var owner_peer_id: int = 0
	var hull: float = 1.0
	var position: Vector2 = Vector2.ZERO
	var is_carrier: bool = false
	var is_wing: bool = false
	var docked: bool = false
	var wing_idx: int = -1
	var order: int = 0          # WingOrder.ESCORT == 0
	var dock_timer: float = 0.0
	var waypoints: Array = []
	var insys_jump_remaining: float = -1.0
	var insys_jump_cooldown: float = 0.0


func _carrier(id: int, owner: int, team: int, pos: Vector2) -> FakeUnit:
	var u := FakeUnit.new()
	u.id = id; u.owner_peer_id = owner; u.team = team; u.position = pos
	u.is_carrier = true
	return u


func _wing_craft(id: int, owner: int, team: int, wing_idx: int, pos: Vector2,
		docked: bool, dock_timer: float) -> FakeUnit:
	var u := FakeUnit.new()
	u.id = id; u.owner_peer_id = owner; u.team = team; u.wing_idx = wing_idx
	u.position = pos; u.is_wing = true; u.docked = docked; u.dock_timer = dock_timer
	return u


func _enemy(id: int, team: int, pos: Vector2) -> FakeUnit:
	var u := FakeUnit.new()
	u.id = id; u.team = team; u.position = pos
	u.is_carrier = true   # enemy capital — counts for centroid + nearest
	return u


# Nearest-enemy stub mirroring _nearest_in_range's contract (fog-free, returns
# nearest live unit of target_team within max_dist, or null).
func _nearest_stub(units: Array) -> Callable:
	return func(from: Vector2, target_team: int, max_dist: float):
		var best = null
		var best_d2 := max_dist * max_dist
		for u in units:
			if u.team != target_team or u.hull <= 0.0 or u.docked:
				continue
			var d2: float = from.distance_squared_to(u.position)
			if d2 < best_d2:
				best_d2 = d2
				best = u
		return best


func run() -> void:
	_test_determinism()
	_test_ready_reserve_launches()
	_test_airborne_wing_attacks()
	_test_carrier_waypoint_toward_enemy()
	_test_no_bots_is_noop()
	_test_enemy_search_is_finite()
	_test_no_enemy_holds_wings()
	_test_cadence_gate_deterministic()
	_test_not_ready_reserve_does_not_launch()
	_test_far_enemy_triggers_jump()
	_test_no_jump_while_channeling_or_cooling()
	_test_no_jump_when_close()
	_test_jump_range_mirrors_tactical_view()


func _build_world() -> Array:
	# Bot commander (owner 5000, team 0): a carrier, one airborne wing (2 craft),
	# one docked-ready reserve wing (2 craft). Plus an enemy capital on team 1.
	var units: Array = []
	units.append(_carrier(1, 5000, 0, Vector2(1000, 1000)))
	# Airborne wing (wing_idx 10): craft 2,3 — order ESCORT (0).
	units.append(_wing_craft(2, 5000, 0, 10, Vector2(1050, 1000), false, 0.0))
	units.append(_wing_craft(3, 5000, 0, 10, Vector2(1080, 1020), false, 0.0))
	# Docked-ready reserve wing (wing_idx 11): craft 4,5 — docked, dock_timer 0.
	units.append(_wing_craft(4, 5000, 0, 11, Vector2(1000, 1000), true, 0.0))
	units.append(_wing_craft(5, 5000, 0, 11, Vector2(1000, 1000), true, 0.0))
	# Enemy capital far to the right.
	units.append(_enemy(9, 1, Vector2(8000, 1000)))
	return units


func _decide(units: Array) -> Array:
	return Controller.decide(units, [5000], 30, 12345, _nearest_stub(units))


# Serialize a command list to comparable dicts (apply-order preserved).
func _serialize(cmds: Array) -> Array:
	var out: Array = []
	for c in cmds:
		out.append(c.to_dict())
	return out


func _test_determinism() -> void:
	var u1 := _build_world()
	var u2 := _build_world()
	var a := _serialize(_decide(u1))
	var b := _serialize(_decide(u2))
	eq("determinism: identical command count", a.size(), b.size())
	eq("determinism: identical command list", a, b)
	ok("determinism: produced at least one command", a.size() > 0)


func _test_ready_reserve_launches() -> void:
	var units := _build_world()
	var cmds := _decide(units)
	var launched_wing4 := false
	for c in cmds:
		if c.kind == CommandDataScript.Kind.LAUNCH_WING and c.unit_id == 4:
			launched_wing4 = true
	ok("ready reserve wing leader (id 4) gets LAUNCH_WING", launched_wing4)


func _test_airborne_wing_attacks() -> void:
	var units := _build_world()
	var cmds := _decide(units)
	# Airborne wing leader is craft id 2 (lowest id of wing_idx 10).
	var attacked := false
	for c in cmds:
		if c.kind == CommandDataScript.Kind.SET_ORDER and c.unit_id == 2 \
				and c.i0 == Controller.ORDER_ATTACK:
			attacked = true
	ok("airborne wing leader (id 2) gets SET_ORDER ATTACK", attacked)


func _test_carrier_waypoint_toward_enemy() -> void:
	var units := _build_world()
	var cmds := _decide(units)
	var wp_cmd = null
	for c in cmds:
		if c.kind == CommandDataScript.Kind.ADD_WAYPOINT and c.unit_id == 1:
			wp_cmd = c
	ok("carrier (id 1) gets an ADD_WAYPOINT", wp_cmd != null)
	if wp_cmd != null:
		# Enemy is to the right (x 8000); waypoint should advance rightward from
		# the carrier's x (1000).
		ok("carrier waypoint advances toward enemy (x increases)",
			wp_cmd.v0.x > 1000.0)


func _test_no_bots_is_noop() -> void:
	var units := _build_world()
	var cmds: Array = Controller.decide(units, [], 30, 12345, _nearest_stub(units))
	eq("no bot owners → empty command list", cmds.size(), 0)


# TacticalView's bucket search finds nothing for a non-finite radius, so the
# controller must never ask with one (the bug that left bot wings on ESCORT).
func _test_enemy_search_is_finite() -> void:
	var units := _build_world()
	var inner: Callable = _nearest_stub(units)
	var asked_finite := [true]
	var strict := func(from: Vector2, target_team: int, max_dist: float):
		if not is_finite(max_dist):
			asked_finite[0] = false
			return null
		return inner.call(from, target_team, max_dist)
	var cmds: Array = Controller.decide(units, [5000], 30, 12345, strict)
	ok("enemy search radius is finite", asked_finite[0])
	ok("enemy search radius covers the world diagonal",
		Controller.ENEMY_SEARCH_RANGE > Vector2(19800, 14140).length())
	var attacked := false
	for c in cmds:
		if c.kind == CommandDataScript.Kind.SET_ORDER and c.i0 == Controller.ORDER_ATTACK:
			attacked = true
	ok("finite-radius lookup still orders ATTACK", attacked)


func _test_no_enemy_holds_wings() -> void:
	# No enemy on the board → airborne wing should NOT be ordered to ATTACK.
	var units: Array = []
	units.append(_carrier(1, 5000, 0, Vector2(1000, 1000)))
	units.append(_wing_craft(2, 5000, 0, 10, Vector2(1050, 1000), false, 0.0))
	var cmds: Array = Controller.decide(units, [5000], 30, 12345, _nearest_stub(units))
	var any_attack := false
	for c in cmds:
		if c.kind == CommandDataScript.Kind.SET_ORDER and c.i0 == Controller.ORDER_ATTACK:
			any_attack = true
	ok("no enemy → no ATTACK order issued", not any_attack)


func _test_cadence_gate_deterministic() -> void:
	ok("tick 0 does NOT decide", not Controller.should_decide(0))
	ok("tick 30 decides", Controller.should_decide(30))
	ok("tick 31 does NOT decide", not Controller.should_decide(31))
	ok("tick 60 decides", Controller.should_decide(60))
	# Same tick → same answer (purity).
	eq("cadence is a pure function of tick",
		Controller.should_decide(45), Controller.should_decide(45))


func _test_not_ready_reserve_does_not_launch() -> void:
	# Reserve wing with one craft still rearming (dock_timer > 0) is NOT ready.
	var units: Array = []
	units.append(_carrier(1, 5000, 0, Vector2(1000, 1000)))
	units.append(_wing_craft(4, 5000, 0, 11, Vector2(1000, 1000), true, 5.0))
	units.append(_wing_craft(5, 5000, 0, 11, Vector2(1000, 1000), true, 0.0))
	var cmds: Array = Controller.decide(units, [5000], 30, 12345, _nearest_stub(units))
	var launched := false
	for c in cmds:
		if c.kind == CommandDataScript.Kind.LAUNCH_WING:
			launched = true
	ok("reserve with a rearming craft does NOT launch", not launched)


func _jump_cmd(cmds: Array):
	for c in cmds:
		if c.kind == CommandDataScript.Kind.CARRIER_JUMP:
			return c
	return null


func _test_far_enemy_triggers_jump() -> void:
	# Enemy 7000 away, drive charged → jump toward it, stopping JUMP_STANDOFF short.
	var cmds := _decide(_build_world())
	var j = _jump_cmd(cmds)
	ok("far enemy + ready drive → CARRIER_JUMP", j != null)
	if j != null:
		eq("jump is issued for the bot carrier", j.unit_id, 1)
		ok("jump lands JUMP_STANDOFF short of the enemy",
			absf(j.v0.x - (8000.0 - Controller.JUMP_STANDOFF)) < 0.01 and absf(j.v0.y - 1000.0) < 0.01)
	# Very far enemy → hop capped at the jump range.
	var units: Array = [_carrier(1, 5000, 0, Vector2(0, 1000)), _enemy(9, 1, Vector2(20000, 1000))]
	var far = _jump_cmd(Controller.decide(units, [5000], 30, 12345, _nearest_stub(units)))
	ok("hop is capped at JUMP_RANGE", far != null and absf(far.v0.x - Controller.JUMP_RANGE) < 0.01)


func _test_no_jump_while_channeling_or_cooling() -> void:
	var units := _build_world()
	units[0].insys_jump_remaining = 4.0
	ok("no jump while channeling", _jump_cmd(_decide(units)) == null)
	units[0].insys_jump_remaining = -1.0
	units[0].insys_jump_cooldown = 20.0
	ok("no jump while cooling down", _jump_cmd(_decide(units)) == null)


func _test_no_jump_when_close() -> void:
	var units: Array = [_carrier(1, 5000, 0, Vector2(1000, 1000)), _enemy(9, 1, Vector2(3000, 1000))]
	var cmds: Array = Controller.decide(units, [5000], 30, 12345, _nearest_stub(units))
	ok("enemy within JUMP_MIN_DIST → no jump", _jump_cmd(cmds) == null)


func _test_jump_range_mirrors_tactical_view() -> void:
	var tv = load("res://scripts/ui/TacticalView.gd")
	eq("JUMP_RANGE mirrors TacticalView.CARRIER_INSYS_JUMP_RANGE",
		Controller.JUMP_RANGE, tv.CARRIER_INSYS_JUMP_RANGE)
