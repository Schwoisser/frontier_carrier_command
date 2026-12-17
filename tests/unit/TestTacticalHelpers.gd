extends "res://tests/TestBase.gd"

# ── Tactical sim helpers, called directly ────────────────────────────────────
#
# Fog of war, firing arcs, steering and the dock / rearm cycle, exercised on
# the REAL TacticalView code. Nothing here copies a production formula: the
# expected numbers come from TacticalView's own constants.
#
# Most tests use a bare `TacticalView.new()` that never enters the tree (no
# _ready, no campaign): the helpers under test only read `_units` and a few
# plain fields. The dock cycle needs the sim step that ticks the timers, so
# that one test mounts the scene on a fresh campaign.

const TV = preload("res://scripts/ui/TacticalView.gd")
const TacticalScene = preload("res://scenes/TacticalView.tscn")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")

const DT: float = TV.SIM_DT


func _init() -> void:
	super("TacticalHelpers")


func run() -> void:
	_test_fog_range()
	_test_fog_is_per_side()
	_test_fog_primary_target_not_revealed()
	_test_fog_last_known_memory()
	_test_fog_docked_cloaked_and_nebula()
	_test_in_arc()
	_test_rotate_toward()
	_test_steer_toward()
	_test_dock_rearm_cycle()


# ── Harness ─────────────────────────────────────────────────────────────────

# A unit in a bare view. Sensorless and immobile unless the test says otherwise.
func _unit(v: Node, id: int, team: int, pos: Vector2, detect: float = 0.0):
	var u = TV.TUnit.new()
	u.id = id
	u.team = team
	u.position = pos
	u.detect_range = detect
	v._units[id] = u
	return u


# ── Fog of war ──────────────────────────────────────────────────────────────

func _test_fog_range() -> void:
	var v: Node = TV.new()
	_unit(v, 1, 0, Vector2.ZERO, 400.0)
	var near = _unit(v, 2, 1, Vector2(399.0, 0.0))
	var far = _unit(v, 3, 1, Vector2(401.0, 0.0))
	v._update_visibility()
	ok("enemy inside detect range is visible", v._vis_set_for(0).has(near.id))
	ok("enemy outside detect range is not", not v._vis_set_for(0).has(far.id))
	eq("the visible-unit list holds exactly the seen enemy", v._vis_units_for(0), [near])
	ok("fog hides the unseen enemy from the local side", v._fog_hidden(far))
	ok("fog does not hide the seen enemy", not v._fog_hidden(near))

	# A dead enemy in range is not seen.
	near.hull = 0.0
	v._update_visibility()
	ok("a dead enemy is not visible", not v._vis_set_for(0).has(near.id))
	v.free()


func _test_fog_is_per_side() -> void:
	var v: Node = TV.new()
	var scout = _unit(v, 1, 0, Vector2.ZERO, 400.0)
	var picket = _unit(v, 2, 1, Vector2(500.0, 0.0), 600.0)
	v._update_visibility()
	ok("the longer-ranged enemy sees the friendly", v._vis_set_for(1).has(scout.id))
	ok("the friendly does not see it back", not v._vis_set_for(0).has(picket.id))
	eq("side 1's visible-unit list holds the friendly", v._vis_units_for(1), [scout])
	eq("side 0's visible-unit list is empty", v._vis_units_for(0), [])
	ok("side 1 remembers the friendly", v._last_known_for(1).has(scout.id))
	ok("side 0 remembers nothing", v._last_known_for(0).is_empty())
	v.free()


func _test_fog_primary_target_not_revealed() -> void:
	var v: Node = TV.new()
	_unit(v, 1, 0, Vector2.ZERO, 400.0)
	var target = _unit(v, 2, 1, Vector2(3000.0, 0.0), 300.0)
	target.is_primary_target = true
	v._primary_id = target.id
	v._update_visibility()
	ok("the primary target is not auto-revealed", not v._vis_set_for(0).has(target.id))
	ok("…and has no last-known entry", not v._last_known_for(0).has(target.id))
	target.position = Vector2(300.0, 0.0)
	v._update_visibility()
	ok("it shows once scouted like any other enemy", v._vis_set_for(0).has(target.id))
	v.free()


func _test_fog_last_known_memory() -> void:
	var v: Node = TV.new()
	_unit(v, 1, 0, Vector2.ZERO, 400.0)
	var e = _unit(v, 2, 1, Vector2(300.0, 40.0))
	e.unit_type = "frigate"
	e.facing = 1.25
	v._mission_time = 7.0
	v._update_visibility()
	var mem: Dictionary = v._last_known_for(0)
	ok("a seen enemy is remembered", mem.has(e.id))
	eq("memory holds its position", mem[e.id]["pos"], Vector2(300.0, 40.0))
	eq("memory holds its type", mem[e.id]["type"], "frigate")
	approx("memory holds its facing", float(mem[e.id]["facing"]), 1.25)
	approx("memory is stamped with the sighting time", float(mem[e.id]["last_seen"]), 7.0)

	# It leaves sensor range: the entry stays, frozen at the last sighting.
	e.position = Vector2(2000.0, 0.0)
	v._mission_time = 9.0
	v._update_visibility()
	ok("out of range it is no longer visible", not v._vis_set_for(0).has(e.id))
	ok("…but still remembered", mem.has(e.id))
	eq("…at the place it was last seen", mem[e.id]["pos"], Vector2(300.0, 40.0))
	approx("…at the time it was last seen", float(mem[e.id]["last_seen"]), 7.0)

	# It dies: the ghost lingers GHOST_LINGER seconds, then is dropped.
	e.hull = 0.0
	v._update_visibility()
	ok("a dead unit's ghost lingers", mem.has(e.id))
	v._mission_time += TV.GHOST_LINGER * 0.5
	v._update_visibility()
	ok("…for less than GHOST_LINGER", mem.has(e.id))
	v._mission_time += TV.GHOST_LINGER * 0.5
	v._update_visibility()
	ok("…and is pruned after it", not mem.has(e.id))
	v.free()


func _test_fog_docked_cloaked_and_nebula() -> void:
	var v: Node = TV.new()
	var scout = _unit(v, 1, 0, Vector2.ZERO, 400.0)
	var e = _unit(v, 2, 1, Vector2(300.0, 0.0), 600.0)

	# A docked craft is inside its carrier: it neither sees nor is seen.
	scout.docked = true
	v._update_visibility()
	ok("a docked craft sees nothing", not v._vis_set_for(0).has(e.id))
	ok("a docked craft is not seen", not v._vis_set_for(1).has(scout.id))
	scout.docked = false

	# A cloaked enemy is not seen, but still sees.
	e.cloak_until = v._mission_time + 5.0
	v._update_visibility()
	ok("a cloaked enemy is not visible", not v._vis_set_for(0).has(e.id))
	ok("a cloaked enemy still sees", v._vis_set_for(1).has(scout.id))
	e.cloak_until = -1.0
	v._update_visibility()
	ok("it is visible again once the cloak drops", v._vis_set_for(0).has(e.id))

	# A nebula over the observer multiplies its detect range.
	v._hazards.append({"kind": "nebula", "center": Vector2.ZERO, "radius": 60.0,
		"blobs": [{"off": Vector2.ZERO, "r": 60.0}]})
	ok("the observer is inside the nebula", v._in_nebula(scout.position))
	e.detect_range = 0.0
	var reach: float = scout.detect_range * TV.NEBULA_SENSOR_MULT
	e.position = Vector2(reach + 5.0, 0.0)
	v._update_visibility()
	ok("a nebula cuts detect range", not v._vis_set_for(0).has(e.id))
	e.position = Vector2(reach - 5.0, 0.0)
	v._update_visibility()
	ok("…down to NEBULA_SENSOR_MULT of it", v._vis_set_for(0).has(e.id))
	v.free()


# ── Firing arcs ─────────────────────────────────────────────────────────────

func _at(deg: float) -> Vector2:
	return Vector2.RIGHT.rotated(deg_to_rad(deg)) * 100.0


func _test_in_arc() -> void:
	var v: Node = TV.new()
	var c: Node = v
	var o := Vector2.ZERO
	var half: float = deg_to_rad(45.0)

	# Fore arc, facing +X.
	ok("fore: dead ahead", c._in_arc(0.0, o, _at(0.0), 0.0, half))
	ok("fore: 44° off the bow", c._in_arc(0.0, o, _at(44.0), 0.0, half))
	ok("fore: 44° off the other bow", c._in_arc(0.0, o, _at(-44.0), 0.0, half))
	ok("fore: 46° is outside", not c._in_arc(0.0, o, _at(46.0), 0.0, half))
	ok("fore: astern is outside", not c._in_arc(0.0, o, _at(180.0), 0.0, half))

	# The arc turns with the hull and moves with the shooter.
	ok("fore arc follows the facing", c._in_arc(PI * 0.5, o, _at(90.0), 0.0, half))
	ok("…and no longer covers the old bow", not c._in_arc(PI * 0.5, o, _at(0.0), 0.0, half))
	ok("the bearing is taken from the shooter's position",
		c._in_arc(0.0, Vector2(500.0, 500.0), Vector2(600.0, 500.0), 0.0, half))
	ok("…not from the origin",
		not c._in_arc(0.0, Vector2(500.0, 500.0), Vector2(400.0, 500.0), 0.0, half))

	# Offset arcs: aft and the two beams.
	ok("aft: astern", c._in_arc(0.0, o, _at(180.0), PI, half))
	ok("aft: ahead is outside", not c._in_arc(0.0, o, _at(0.0), PI, half))
	ok("beam +90°", c._in_arc(0.0, o, _at(90.0), PI * 0.5, half))
	ok("beam +90° does not cover the other side",
		not c._in_arc(0.0, o, _at(-90.0), PI * 0.5, half))
	ok("beam -90°", c._in_arc(0.0, o, _at(-90.0), -PI * 0.5, half))

	# The ±PI seam: an aft arc spans it, and so can a facing.
	ok("aft arc spans the seam (+170°)", c._in_arc(0.0, o, _at(170.0), PI, half))
	ok("aft arc spans the seam (-170°)", c._in_arc(0.0, o, _at(-170.0), PI, half))
	ok("a facing near +PI sees a target near -PI",
		c._in_arc(deg_to_rad(175.0), o, _at(-175.0), 0.0, deg_to_rad(15.0)))

	# Omni mounts and a target on top of the shooter.
	ok("arc_half >= PI is omni", c._in_arc(0.0, o, _at(180.0), 0.0, PI))
	ok("a coincident target is always in arc", c._in_arc(0.0, o, o, PI, deg_to_rad(1.0)))
	v.free()


# ── Steering ────────────────────────────────────────────────────────────────

func _test_rotate_toward() -> void:
	var v: Node = TV.new()
	var c: Node = v
	approx("a turn within the step lands on the target", c._rotate_toward(0.0, 0.2, 0.5), 0.2)
	approx("a longer turn is capped at the step", c._rotate_toward(0.0, 1.0, 0.25), 0.25)
	approx("…in the negative direction too", c._rotate_toward(0.0, -1.0, 0.25), -0.25)
	approx("no turn needed", c._rotate_toward(1.3, 1.3, 0.1), 1.3)
	# 3.0 → -3.0 is 0.283 rad the short way (through +PI), not 6 rad back.
	approx("turns the short way across the seam", c._rotate_toward(3.0, -3.0, 0.1), 3.1)
	approx("…and the other way round", c._rotate_toward(-3.0, 3.0, 0.1), -3.1)
	approx("lands on the target across the seam", c._rotate_toward(3.0, -3.0, 0.5), -3.0)
	v.free()


func _test_steer_toward() -> void:
	var v: Node = TV.new()
	var c: Node = v

	# One step from rest toward a point 90° off the bow: turn first, thrust
	# along the NEW facing, velocity limited by acceleration.
	var u = _unit(v, 1, 0, Vector2.ZERO)
	u.speed = 100.0
	u.accel = 50.0
	u.turn_rate = 1.0
	c._steer_toward(u, Vector2(0.0, 1000.0), 0.1)
	approx("facing turns by turn_rate × dt", u.facing, 0.1)
	approx("speed gains accel × dt", u.velocity.length(), 5.0)
	approx("thrust is along the facing", u.velocity.angle(), 0.1)
	ok("position integrates the velocity", u.position.is_equal_approx(u.velocity * 0.1))

	# Flown to a destination: never faster than speed × speed_mul, and it arrives.
	u = _unit(v, 2, 0, Vector2.ZERO)
	u.speed = 60.0
	u.accel = 600.0
	u.turn_rate = 3.0
	u.speed_mul = 1.5
	var dest := Vector2(500.0, 300.0)
	var top: float = 0.0
	var closest: float = INF
	for i in 600:
		c._steer_toward(u, dest, DT)
		top = maxf(top, u.velocity.length())
		closest = minf(closest, u.position.distance_to(dest))
	approx("top speed is speed × speed_mul", top, 90.0, 0.01)
	ok("it reaches the destination", closest < 5.0)

	# On the destination it brakes instead of thrusting.
	u = _unit(v, 3, 0, Vector2(50.0, 50.0))
	u.speed = 100.0
	u.accel = 50.0
	u.velocity = Vector2(10.0, 0.0)
	u.facing = 0.7
	c._steer_toward(u, Vector2(50.0, 50.0), 0.1)
	approx("at the destination velocity bleeds by accel × dt", u.velocity.length(), 5.0)
	approx("…without turning", u.facing, 0.7)

	# A stationary hull (station, escort target) never moves or turns.
	u = _unit(v, 4, 0, Vector2(10.0, 20.0))
	u.speed = 0.0
	u.accel = 0.0
	c._steer_toward(u, Vector2(900.0, 900.0), 1.0)
	eq("a stationary unit stays put", u.position, Vector2(10.0, 20.0))
	approx("a stationary unit does not turn", u.facing, 0.0)

	# Siege Mode anchors the hull: no turn, no thrust, velocity bleeds off.
	u = _unit(v, 5, 0, Vector2.ZERO)
	u.speed = 100.0
	u.accel = 50.0
	u.velocity = Vector2(10.0, 0.0)
	u.siege_until = v._mission_time + 5.0
	c._steer_toward(u, Vector2(0.0, 1000.0), 0.1)
	approx("a sieged unit does not turn", u.facing, 0.0)
	approx("a sieged unit bleeds velocity", u.velocity.length(), 5.0)
	v.free()


# ── Dock / rearm cycle ──────────────────────────────────────────────────────

func _mount() -> Node:
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	(Engine.get_main_loop() as SceneTree).root.add_child(v)
	return v


func _unmount(v: Node) -> void:
	(Engine.get_main_loop() as SceneTree).root.remove_child(v)
	v.free()


# A player wing is launched, shot up, emptied and recalled. It must dock, sit
# out REARM_TIME plus the repair time for its damage, mend while it waits,
# refuse to launch early, and come back out whole and fully armed.
func _test_dock_rearm_cycle() -> void:
	GameManager.local_peer_id = 0
	GameManager.new_campaign(18, 0x5EED_1234)
	GameManager.reserve_wing_indices.assign([0, 1, 2, 3])
	GameManager.deployed_wing_indices.clear()
	var v := _mount()
	for i in 3:
		v.sim_step_once()

	# The first small-craft wing of the local fleet (it carries ordnance).
	var ids: Array = v._units.keys()
	ids.sort()
	var leader = null
	for id: int in ids:
		var u = v._units[id]
		if u.is_wing and not u.ai_controlled and u.docked and u.craft_idx == 0 \
				and u.max_missiles + u.max_ammo + u.max_torpedoes > 0:
			leader = u
			break
	ok("the fleet has a docked wing with ordnance", leader != null)
	if leader == null:
		_unmount(v)
		return
	var flights: RefCounted = v._wing_flights
	var craft: Array = v._wing_craft(leader.wing_idx, leader.team)
	var carrier = v._carrier_for(leader)

	v.apply_command_external(CommandDataScript.launch_wing(leader.id))
	v.sim_step_once()
	var airborne := true
	for c in craft:
		airborne = airborne and not c.docked
	ok("the whole wing launches", airborne)

	# Shoot up the leader, empty every craft, and recall the wing at the deck.
	const DAMAGE: float = 0.25
	var fuel_before: float = GameManager.fuel
	for c in craft:
		c.missiles = 0
		c.ammo = 0
		c.torpedoes = 0
		c.order = TV.WingOrder.RECALL
		c.position = carrier.position + Vector2(5.0, 0.0)
		c.velocity = Vector2.ZERO
	leader.hull = 1.0 - DAMAGE
	v.sim_step_once()
	var all_docked := true
	for c in craft:
		all_docked = all_docked and c.docked
	ok("a recalled wing at the carrier docks", all_docked)
	approx("a damaged craft docks for REARM_TIME + damage × REPAIR_TIME_SCALE",
		leader.dock_total, TV.REARM_TIME + DAMAGE * TV.REPAIR_TIME_SCALE)
	if craft.size() > 1:
		approx("an undamaged craft docks for REARM_TIME", craft[1].dock_total, TV.REARM_TIME)
	ok("docking draws fuel from the carrier", GameManager.fuel < fuel_before)

	# Part-way through: still mending, not launchable.
	for i in 60:
		v.sim_step_once()
	ok("the timer runs down", leader.dock_timer > 0.0 and leader.dock_timer < leader.dock_total)
	ok("the hull mends while docked", leader.hull > 1.0 - DAMAGE and leader.hull < 1.0)
	ok("the wing is not ready while a craft is rearming",
		not flights._wing_all_ready_to_launch(leader.wing_idx, leader.team))
	approx("the wing's rearm bar tracks its slowest craft",
		flights._wing_max_dock_timer(leader.wing_idx, leader.team), leader.dock_timer)
	v.apply_command_external(CommandDataScript.launch_wing(leader.id))
	ok("a launch order during rearm is refused", leader.docked)

	# Sit out the rest of the cycle.
	var ticks := 60
	var limit: int = int(leader.dock_total / DT) + 30
	while leader.dock_timer > 0.0 and ticks < limit:
		v.sim_step_once()
		ticks += 1
	approx("the cycle takes its dock time", float(ticks) * DT, leader.dock_total, 2.0 * DT)
	approx("the hull is whole when the timer ends", leader.hull, 1.0, 0.005)
	ok("the wing is ready to launch",
		flights._wing_all_ready_to_launch(leader.wing_idx, leader.team))

	v.apply_command_external(CommandDataScript.launch_wing(leader.id))
	var relaunched := true
	var rearmed := true
	for c in craft:
		relaunched = relaunched and not c.docked
		rearmed = rearmed and c.missiles == c.max_missiles and c.ammo == c.max_ammo \
			and c.torpedoes == c.max_torpedoes
	ok("the wing relaunches", relaunched)
	ok("every craft relaunches with full ordnance", rearmed)

	_unmount(v)
	GameManager.new_campaign(18, 0x5EED_1234)
	SaveManager.delete_save()
