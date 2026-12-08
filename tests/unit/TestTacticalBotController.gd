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
#   3. an airborne bot wing with nothing in reach advances to the rally point;
#      with an enemy in reach it gets SET_STRIKE_TARGET on a role-scored pick
#      (screen craft guard the carrier, strike craft take capitals, hysteresis),
#   4. the carrier holds CARRIER_STANDOFF from the nearest enemy COMBAT unit
#      (not the enemy carrier), stops inside the band, retreats from capitals,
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
	var craft_idx: int = 0
	var unit_type: String = ""
	var strike_target_id: int = -1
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
	u.unit_type = "FIGHTER"
	u.craft_idx = id % 2   # ids 2/4 lead their wings, 3/5 follow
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
	_test_airborne_wing_advances_to_rally()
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
	_test_order_consts_mirror_tactical_view()
	_test_standoff_measured_from_combat_units()
	_test_carrier_holds_inside_band()
	_test_carrier_does_not_flee_wings()
	_test_carrier_retreats_from_capital()
	_test_wing_strikes_visible_enemy()
	_test_strike_craft_prefer_capitals()
	_test_screen_guards_carrier()
	_test_target_hysteresis()
	_test_only_seen_enemies_are_targets()
	_test_recalling_wing_left_alone()
	_test_leader_is_lowest_craft_idx()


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


func _test_airborne_wing_advances_to_rally() -> void:
	# The only enemy is 7000 px away — out of every wing's engage radius — so
	# the airborne leader (id 2) advances to the rally point ahead of the carrier.
	var units := _build_world()
	var cmds := _decide(units)
	var wp = null
	for c in cmds:
		if c.kind == CommandDataScript.Kind.ADD_WAYPOINT and c.unit_id == 2:
			wp = c
	ok("wing with nothing in reach gets an ADD_WAYPOINT (rally)", wp != null)
	if wp != null:
		var want: Vector2 = Controller.rally_point(units[0], Vector2(8000, 1000))
		ok("rally point sits ahead of the carrier toward the enemy",
			wp.v0.distance_to(want) < 0.01 and wp.v0.x > 1000.0)
	for c in cmds:
		ok("no follower (id 3) gets its own order", c.unit_id != 3)


func _test_carrier_waypoint_toward_enemy() -> void:
	var units := _build_world()
	var cmds := _decide(units)
	var wp_cmd = null
	for c in cmds:
		if c.kind == CommandDataScript.Kind.ADD_WAYPOINT and c.unit_id == 1:
			wp_cmd = c
	ok("carrier (id 1) gets an ADD_WAYPOINT", wp_cmd != null)
	if wp_cmd != null:
		# Only the enemy carrier is out (x 8000): the carrier advances to
		# CARRIER_STANDOFF short of it.
		ok("carrier waypoint stops CARRIER_STANDOFF short of the enemy",
			absf(wp_cmd.v0.x - (8000.0 - Controller.CARRIER_STANDOFF)) < 0.01)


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
	var ordered := false
	for c in cmds:
		if c.unit_id == 2 and (c.kind == CommandDataScript.Kind.ADD_WAYPOINT
				or c.kind == CommandDataScript.Kind.SET_STRIKE_TARGET):
			ordered = true
	ok("finite-radius lookup still orders the wing forward", ordered)


func _test_no_enemy_holds_wings() -> void:
	# No enemy on the board → airborne wing should NOT be ordered to ATTACK.
	var units: Array = []
	units.append(_carrier(1, 5000, 0, Vector2(1000, 1000)))
	units.append(_wing_craft(2, 5000, 0, 10, Vector2(1050, 1000), false, 0.0))
	var cmds: Array = Controller.decide(units, [5000], 30, 12345, _nearest_stub(units))
	ok("no enemy → no command at all", cmds.is_empty())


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


func _test_order_consts_mirror_tactical_view() -> void:
	var tv = load("res://scripts/ui/TacticalView.gd")
	eq("ORDER_ATTACK mirrors WingOrder.ATTACK", Controller.ORDER_ATTACK, tv.WingOrder.ATTACK)
	eq("ORDER_STRIKE mirrors WingOrder.STRIKE", Controller.ORDER_STRIKE, tv.WingOrder.STRIKE)
	eq("ORDER_RECALL mirrors WingOrder.RECALL", Controller.ORDER_RECALL, tv.WingOrder.RECALL)
	eq("ORDER_WAYPOINT mirrors WingOrder.WAYPOINT", Controller.ORDER_WAYPOINT, tv.WingOrder.WAYPOINT)


# ── Standoff / target-choice fixtures ───────────────────────────────────────

func _foe(id: int, unit_type: String, pos: Vector2) -> FakeUnit:
	var u := FakeUnit.new()
	u.id = id; u.team = 1; u.owner_peer_id = 7000; u.position = pos
	u.unit_type = unit_type; u.is_wing = true; u.wing_idx = id
	return u


func _own_wing(id: int, unit_type: String, pos: Vector2) -> FakeUnit:
	var u := FakeUnit.new()
	u.id = id; u.team = 0; u.owner_peer_id = 5000; u.position = pos
	u.unit_type = unit_type; u.is_wing = true; u.wing_idx = id
	return u


func _cmds_for(cmds: Array, unit_id: int, kind: int) -> Array:
	var out: Array = []
	for c in cmds:
		if c.unit_id == unit_id and c.kind == kind:
			out.append(c)
	return out


func _run(units: Array, visible_fn: Callable = Callable()) -> Array:
	return Controller.decide(units, [5000], 30, 12345, _nearest_stub(units), visible_fn)


func _test_standoff_measured_from_combat_units() -> void:
	# Enemy carrier at x 3000, its fighter screen out front at x 2500. The
	# standoff is measured from the screen: carrier stops at 2500 - 1500 = 1000,
	# not at 3000 - 1500 = 1500.
	var units: Array = [_carrier(1, 5000, 0, Vector2(0, 5000)),
		_enemy(9, 1, Vector2(3000, 5000)), _foe(20, "FIGHTER", Vector2(2500, 5000))]
	var wps := _cmds_for(_run(units), 1, CommandDataScript.Kind.ADD_WAYPOINT)
	ok("carrier advances on the enemy screen", wps.size() == 1)
	if wps.size() == 1:
		ok("standoff measured from the enemy screen, not its carrier",
			absf(wps[0].v0.x - (2500.0 - Controller.CARRIER_STANDOFF)) < 0.01)


func _test_carrier_holds_inside_band() -> void:
	# Enemy screen at CARRIER_STANDOFF + 100: inside the hold band → no new
	# waypoint, and a queued one is cleared so the carrier stops.
	var c := _carrier(1, 5000, 0, Vector2(5000, 5000))
	c.waypoints = [Vector2(9000, 5000)]
	var units: Array = [c, _foe(20, "FIGHTER", Vector2(5000 + Controller.CARRIER_STANDOFF + 100.0, 5000))]
	var cmds := _run(units)
	ok("inside the band: no carrier waypoint",
		_cmds_for(cmds, 1, CommandDataScript.Kind.ADD_WAYPOINT).is_empty())
	ok("inside the band: queued waypoint cleared",
		_cmds_for(cmds, 1, CommandDataScript.Kind.CLEAR_WAYPOINTS).size() == 1)


func _test_carrier_does_not_flee_wings() -> void:
	# Enemy fighters on top of the carrier: no advance into them and no retreat
	# (small craft are the escorts' job, not a reason to run).
	var units: Array = [_carrier(1, 5000, 0, Vector2(5000, 5000)),
		_foe(20, "FIGHTER", Vector2(5300, 5000)), _foe(21, "BOMBER", Vector2(5200, 5100))]
	var cmds := _run(units)
	ok("enemy wings close: carrier holds",
		_cmds_for(cmds, 1, CommandDataScript.Kind.ADD_WAYPOINT).is_empty())


func _test_carrier_retreats_from_capital() -> void:
	# Enemy destroyer 800 px east → back off west to CARRIER_STANDOFF from it.
	var units: Array = [_carrier(1, 5000, 0, Vector2(5000, 5000)),
		_foe(20, "DESTROYER", Vector2(5800, 5000))]
	var wps := _cmds_for(_run(units), 1, CommandDataScript.Kind.ADD_WAYPOINT)
	ok("enemy capital close: carrier gets a waypoint", wps.size() == 1)
	if wps.size() == 1:
		ok("retreat waypoint is CARRIER_STANDOFF from the capital, away from it",
			absf(wps[0].v0.x - (5800.0 - Controller.CARRIER_STANDOFF)) < 0.01
			and absf(wps[0].v0.y - 5000.0) < 0.01)
	# Enemy carrier counts as a capital too.
	var units2: Array = [_carrier(1, 5000, 0, Vector2(5000, 5000)),
		_enemy(9, 1, Vector2(5000, 5600))]
	var wps2 := _cmds_for(_run(units2), 1, CommandDataScript.Kind.ADD_WAYPOINT)
	ok("enemy carrier close: carrier backs off",
		wps2.size() == 1 and wps2[0].v0.y < 5000.0)


func _test_wing_strikes_visible_enemy() -> void:
	var units: Array = [_carrier(1, 5000, 0, Vector2(5000, 5000)),
		_own_wing(2, "FIGHTER", Vector2(6000, 5000)),
		_foe(20, "FIGHTER", Vector2(6800, 5000))]
	var st := _cmds_for(_run(units), 2, CommandDataScript.Kind.SET_STRIKE_TARGET)
	ok("enemy in reach: wing gets SET_STRIKE_TARGET on it",
		st.size() == 1 and st[0].i0 == 20)
	# Already striking it → no repeat command.
	units[1].order = Controller.ORDER_STRIKE
	units[1].strike_target_id = 20
	ok("already striking that target: no repeat command",
		_cmds_for(_run(units), 2, CommandDataScript.Kind.SET_STRIKE_TARGET).is_empty())


func _test_strike_craft_prefer_capitals() -> void:
	# Enemy fighter 400 px off, enemy destroyer 700 px off.
	var foes: Array = [_foe(20, "FIGHTER", Vector2(6400, 5000)),
		_foe(21, "DESTROYER", Vector2(6700, 5000))]
	var c := _carrier(1, 5000, 0, Vector2(3000, 5000))
	var hf := _own_wing(2, "HEAVY_FIGHTER", Vector2(6000, 5000))
	var fi := _own_wing(3, "FIGHTER", Vector2(6000, 5000))
	eq("heavy fighter (strike) picks the destroyer",
		Controller.pick_target(hf, c, foes).id, 21)
	eq("fighter (screen) picks the fighter",
		Controller.pick_target(fi, c, foes).id, 20)
	var dd := _own_wing(4, "DESTROYER", Vector2(6000, 5000))
	eq("destroyer (torpedo) picks the destroyer",
		Controller.pick_target(dd, c, foes).id, 21)


func _test_screen_guards_carrier() -> void:
	# Fighter out front at x 6000. One enemy fighter near it (x 6500); one enemy
	# bomber further from the fighter but inside the guard ring of our carrier.
	var c := _carrier(1, 5000, 0, Vector2(5000, 5000))
	var foes: Array = [_foe(20, "FIGHTER", Vector2(6500, 5000)),
		_foe(21, "BOMBER", Vector2(5200, 5500))]
	var fi := _own_wing(2, "FIGHTER", Vector2(6000, 5000))
	eq("screen craft intercept the threat to the carrier first",
		Controller.pick_target(fi, c, foes).id, 21)
	# A bomber (strike) does not peel back to guard.
	var bo := _own_wing(3, "BOMBER", Vector2(6000, 5000))
	eq("strike craft ignore the guard ring",
		Controller.pick_target(bo, c, foes).id, 20)


func _test_target_hysteresis() -> void:
	# Striking a fighter 600 px away; another fighter appears 500 px away.
	# Not better by SWITCH_RATIO → keep the current target.
	var units: Array = [_carrier(1, 5000, 0, Vector2(2000, 5000)),
		_own_wing(2, "FIGHTER", Vector2(6000, 5000)),
		_foe(20, "FIGHTER", Vector2(6600, 5000)), _foe(21, "FIGHTER", Vector2(6000, 5500))]
	units[1].order = Controller.ORDER_STRIKE
	units[1].strike_target_id = 20
	ok("slightly better target: wing keeps its current one",
		_cmds_for(_run(units), 2, CommandDataScript.Kind.SET_STRIKE_TARGET).is_empty())
	# Much better (100 px) → switch.
	units[3].position = Vector2(6100, 5000)
	var st := _cmds_for(_run(units), 2, CommandDataScript.Kind.SET_STRIKE_TARGET)
	ok("much better target: wing switches", st.size() == 1 and st[0].i0 == 21)


func _test_only_seen_enemies_are_targets() -> void:
	var units: Array = [_carrier(1, 5000, 0, Vector2(5000, 5000)),
		_own_wing(2, "FIGHTER", Vector2(6000, 5000)),
		_foe(20, "FIGHTER", Vector2(6500, 5000)), _foe(21, "FIGHTER", Vector2(7500, 5000))]
	var only_21 := func(_team: int) -> Array: return [units[3]]
	var st := _cmds_for(_run(units, only_21), 2, CommandDataScript.Kind.SET_STRIKE_TARGET)
	ok("an unseen enemy is never picked, even when nearer",
		st.size() == 1 and st[0].i0 == 21)
	var nothing := func(_team: int) -> Array: return []
	var cmds := _run(units, nothing)
	ok("nothing seen: no strike order",
		_cmds_for(cmds, 2, CommandDataScript.Kind.SET_STRIKE_TARGET).is_empty())
	ok("nothing seen: wing advances to the rally point",
		_cmds_for(cmds, 2, CommandDataScript.Kind.ADD_WAYPOINT).size() == 1)


func _test_recalling_wing_left_alone() -> void:
	var units: Array = [_carrier(1, 5000, 0, Vector2(5000, 5000)),
		_own_wing(2, "FIGHTER", Vector2(6000, 5000)),
		_foe(20, "FIGHTER", Vector2(6500, 5000))]
	units[1].order = Controller.ORDER_RECALL
	for c in _run(units):
		ok("RTB wing gets no order", c.unit_id != 2)


func _test_leader_is_lowest_craft_idx() -> void:
	# Leader (craft 0) has the HIGHER id after a promotion: orders must name it.
	var units: Array = [_carrier(1, 5000, 0, Vector2(5000, 5000)),
		_own_wing(30, "FIGHTER", Vector2(6000, 5000)), _own_wing(31, "FIGHTER", Vector2(6000, 5000)),
		_foe(20, "FIGHTER", Vector2(6500, 5000))]
	units[1].craft_idx = 2; units[1].wing_idx = 7
	units[2].craft_idx = 0; units[2].wing_idx = 7
	var cmds := _run(units)
	ok("orders go to the craft_idx-0 leader",
		_cmds_for(cmds, 31, CommandDataScript.Kind.SET_STRIKE_TARGET).size() == 1
		and _cmds_for(cmds, 30, CommandDataScript.Kind.SET_STRIKE_TARGET).is_empty())
