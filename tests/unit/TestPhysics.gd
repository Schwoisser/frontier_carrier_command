extends "res://tests/TestBase.gd"

# =============================================================================
#  TestPhysics — the movement integrator.
#
#  Rewritten for RefactorPlan 0.2. This suite used to carry a hand-copy of
#  `_rotate_toward`, a `_steer` reimplementation of `_steer_toward`, a
#  `FakeUnit` stand-in for TUnit, a mirror of a unit-vs-unit separation pass,
#  and retyped WING_STATS / ENEMY_STATS tables. Every one of those is now the
#  real thing, called on a mounted TacticalView with real TUnits.
#
#  The copies had drifted hard (see the suite report): the WING_STATS mirror
#  was 6 columns against a live 7 and every row's numbers were stale, the
#  ENEMY_STATS mirror was missing `support_carrier` and claimed a stationary
#  carrier, and the separation mirror modelled a unit-vs-unit push that no
#  longer exists — the live repulsion is `_apply_hazard_pushback`, asteroid
#  fields against capitals only.
# =============================================================================

const TV = preload("res://scripts/ui/TacticalView.gd")
const TacticalScene = preload("res://scenes/TacticalView.tscn")
const WingCombat = preload("res://scripts/sim/WingCombat.gd")

const SEED: int = 0x5EED_9871
const SECTORS: int = 18

# WING_STATS  [speed, attack_power, defense, attack_range, accel, turn, detect]
const W_SPEED := 0
const W_ACCEL := 4
const W_TURN  := 5
const W_DETECT := 6
# ENEMY_STATS [speed, attack_power, defense, attack_range, detect, patrol, accel, turn]
const E_DETECT := 4
const E_ACCEL  := 6
const E_TURN   := 7


func _init() -> void:
	super("Physics")


func run() -> void:
	GameManager.new_campaign(SECTORS, SEED)
	var v := _mount()

	_test_rotate_toward_within_step(v)
	_test_rotate_toward_clamped_step(v)
	_test_rotate_toward_wraparound_short_path(v)
	_test_rotate_toward_zero_step(v)
	_test_rotate_toward_symmetric(v)
	_test_velocity_ramp_one_frame(v)
	_test_velocity_ramp_clamped_to_speed(v)
	_test_turn_rate_limit_during_steer(v)
	_test_momentum_carries_through_turn(v)
	_test_stationary_unit_never_moves(v)
	_test_arrival_bleeds_velocity(v)
	_test_hazard_pushback_shoves_a_capital_out(v)
	_test_hazard_pushback_skips_stationary_and_small_craft(v)
	_test_wing_stats_table_integrity()
	_test_enemy_stats_table_integrity()
	_test_forwarders_reach_the_module(v)
	_test_pursuit_aim_point_geometry(v)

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


# A real TUnit with the physics fields the integrator reads.
func _mover(speed: float, accel: float, turn_rate: float):
	var u = TV.TUnit.new()
	u.speed = speed
	u.accel = accel
	u.turn_rate = turn_rate
	u.position = Vector2.ZERO
	u.velocity = Vector2.ZERO
	u.facing = 0.0
	return u


# ---------------------------------------------------------------------------
# _rotate_toward — the real one
# ---------------------------------------------------------------------------

func _test_rotate_toward_within_step(v: Node) -> void:
	# Step is large enough to reach the target exactly.
	approx("rotate_toward reaches target", v._rotate_toward(0.0, 0.5, 1.0), 0.5)


func _test_rotate_toward_clamped_step(v: Node) -> void:
	# Step caps the rotation magnitude at max_step. 0.9π so the short-path
	# direction is unambiguous (exactly π is symmetric — either sign is valid).
	approx("rotate_toward clamps to max_step",
		v._rotate_toward(0.0, 0.9 * PI, 0.2), 0.2)


func _test_rotate_toward_wraparound_short_path(v: Node) -> void:
	# current = 3.0 rad, target = -3.0 rad: the short path is +0.28 rad over ±π.
	var got: float = v._rotate_toward(3.0, -3.0, 0.05)
	ok("rotate_toward picks the short path across ±π", got > 3.0)


func _test_rotate_toward_zero_step(v: Node) -> void:
	approx("a zero step locks the heading",
		v._rotate_toward(1.0, 2.0, 0.0), 1.0)


func _test_rotate_toward_symmetric(v: Node) -> void:
	var a: float = v._rotate_toward(0.0,  0.5, 0.1)
	var b: float = v._rotate_toward(0.0, -0.5, 0.1)
	approx("rotate_toward is symmetric in +/-", a + b, 0.0, 0.0001)


# ---------------------------------------------------------------------------
# _steer_toward — the real integrator
# ---------------------------------------------------------------------------

func _test_velocity_ramp_one_frame(v: Node) -> void:
	# One 0.1 s frame at accel = 200 toward (1000, 0): velocity.x = 20.
	var u = _mover(100.0, 200.0, 10.0)   # turn_rate large → heading snaps
	v._steer_toward(u, Vector2(1000.0, 0.0), 0.1)
	approx("velocity ramps linearly with accel*delta", u.velocity.x, 20.0, 0.001)
	approx("no lateral drift at zero heading error", u.velocity.y, 0.0, 0.0001)


func _test_velocity_ramp_clamped_to_speed(v: Node) -> void:
	var u = _mover(100.0, 200.0, 10.0)
	for _i in 20:
		v._steer_toward(u, Vector2(10000.0, 0.0), 0.1)
	approx("velocity clamps at the unit's speed", u.velocity.x, 100.0, 0.01)
	# speed_mul is the ability multiplier the integrator applies on top; at the
	# default it must change nothing (a Dive Boost sets it above 1).
	approx("speed_mul defaults to 1", u.speed_mul, 1.0)


func _test_turn_rate_limit_during_steer(v: Node) -> void:
	var u = _mover(50.0, 200.0, 2.0)
	v._steer_toward(u, Vector2(0.0, 1000.0), 0.1)   # destination at +90°
	approx("facing rotates at the turn_rate*delta cap", u.facing, 0.2, 0.001)


func _test_momentum_carries_through_turn(v: Node) -> void:
	# Cruising right at 100, destination flips upward: momentum keeps x > 0.
	var u = _mover(100.0, 200.0, 1.0)
	u.velocity = Vector2(100.0, 0.0)
	v._steer_toward(u, Vector2(0.0, 1000.0), 0.1)
	ok("momentum carries x velocity through the turn", u.velocity.x > 0.0)
	approx("facing rotates exactly turn_rate*delta", u.facing, 0.1, 0.001)


func _test_stationary_unit_never_moves(v: Node) -> void:
	# Stations / idle escort targets: speed 0 AND accel 0 → the integrator
	# returns before touching position.
	var u = _mover(0.0, 0.0, 0.0)
	v._steer_toward(u, Vector2(1000.0, 1000.0), 0.1)
	approx("a stationary unit's position is untouched", u.position.length(), 0.0)
	approx("…and its velocity stays zero", u.velocity.length(), 0.0)


func _test_arrival_bleeds_velocity(v: Node) -> void:
	# Inside the 0.5 px arrival window the integrator brakes instead of steering.
	var u = _mover(100.0, 200.0, 3.0)
	u.velocity = Vector2(50.0, 0.0)
	var dest: Vector2 = u.position
	var f0: float = u.facing
	v._steer_toward(u, dest, 0.1)
	ok("velocity bleeds toward zero at the destination", u.velocity.x < 50.0)
	approx("…and the heading is left alone", u.facing, f0, 0.0001)


# ---------------------------------------------------------------------------
# Repulsion — real _apply_hazard_pushback
#
# The live repulsion is asteroid-field-vs-capital, not unit-vs-unit: small
# craft fly through the rocks, capitals are shoved clear.
# ---------------------------------------------------------------------------

func _capital(v: Node, id: int, pos: Vector2, speed: float):
	var u = TV.TUnit.new()
	u.id = id
	u.team = 0
	u.is_wing = true
	u.unit_type = "CRUISER"     # a player capital wing — _is_capital() is true
	u.position = pos
	u.speed = speed
	v._units[u.id] = u
	return u


# Put one asteroid field at `center` and force the capital-id cache to rebuild.
func _arm_field(v: Node, center: Vector2, radius: float) -> void:
	v._asteroid_hazards = [{"kind": "asteroid", "center": center, "radius": radius}]
	v._capital_ids_built_until = -1.0
	v._mission_time = 0.0


func _test_hazard_pushback_shoves_a_capital_out(v: Node) -> void:
	var centre := Vector2(6000.0, 6000.0)
	v._units.clear()
	var cap = _capital(v, 1, centre + Vector2(100.0, 0.0), 32.0)
	_arm_field(v, centre, 400.0)
	v._apply_hazard_pushback(0.05)
	ok("a capital inside the field is pushed", cap.velocity.length() > 0.0)
	ok("…outward along the field axis", cap.velocity.x > 0.0)
	approx("…with no lateral component", cap.velocity.y, 0.0, 0.0001)
	# The push is capped at speed * 0.6 * delta * 4.
	var cap_limit: float = cap.speed * 0.6 * 0.05 * 4.0
	ok("…and clamped to the per-tick push cap",
		cap.velocity.length() <= cap_limit + 0.0001)

	# Outside the rim (+ margin) there is no push at all.
	var clear_of = _capital(v, 2, centre + Vector2(400.0 + TV.ASTEROID_PUSH_MARGIN + 10.0, 0.0), 32.0)
	v._capital_ids_built_until = -1.0
	v._apply_hazard_pushback(0.05)
	approx("a capital clear of the rim is not pushed",
		clear_of.velocity.length(), 0.0, 0.0001)


func _test_hazard_pushback_skips_stationary_and_small_craft(v: Node) -> void:
	var centre := Vector2(6000.0, 6000.0)
	v._units.clear()
	# speed 0 → skipped outright (a station cannot be shoved).
	var anchored = _capital(v, 1, centre + Vector2(100.0, 0.0), 0.0)
	# A small craft is not a capital, so the field ignores it.
	var fighter = TV.TUnit.new()
	fighter.id = 2
	fighter.team = 0
	fighter.is_wing = true
	fighter.unit_type = "FIGHTER"
	fighter.position = centre + Vector2(100.0, 0.0)
	fighter.speed = 175.0
	v._units[fighter.id] = fighter
	_arm_field(v, centre, 400.0)
	v._apply_hazard_pushback(0.05)
	approx("a zero-speed unit gets zero push", anchored.velocity.length(), 0.0, 0.0001)
	approx("a small craft flies through the rocks",
		fighter.velocity.length(), 0.0, 0.0001)
	v._units.clear()


# ---------------------------------------------------------------------------
# Stat-table integrity — the live tables, not a copy
# ---------------------------------------------------------------------------

func _test_wing_stats_table_integrity() -> void:
	ok("WING_STATS is not empty", not TV.WING_STATS.is_empty())
	for key: String in TV.WING_STATS:
		var s: Array = TV.WING_STATS[key]
		eq("WING_STATS[%s] has 7 fields" % key, s.size(), 7)
		ok("WING_STATS[%s] speed > 0" % key, float(s[W_SPEED]) > 0.0)
		ok("WING_STATS[%s] accel > 0" % key, float(s[W_ACCEL]) > 0.0)
		ok("WING_STATS[%s] turn_rate > 0" % key, float(s[W_TURN]) > 0.0)
		# Every player airframe has sensors — a blind wing can never see a
		# target of its own (see TestFogOfWar).
		ok("WING_STATS[%s] detect_range > 0" % key, float(s[W_DETECT]) > 0.0)
	# Every WingType the roster can hold must have a stat line behind it.
	for wt in WingData.WingType.values():
		var key: String = WingData.WingType.keys()[wt]
		ok("WING_STATS covers %s" % key, TV.WING_STATS.has(key))


func _test_enemy_stats_table_integrity() -> void:
	ok("ENEMY_STATS is not empty", not TV.ENEMY_STATS.is_empty())
	for key: String in TV.ENEMY_STATS:
		var s: Array = TV.ENEMY_STATS[key]
		eq("ENEMY_STATS[%s] has 8 fields" % key, s.size(), 8)
		# Enemy carriers used to be literally stationary (accel 0). They are
		# not any more — every NPC hull can manoeuvre, carriers included.
		ok("ENEMY_STATS[%s] accel > 0" % key, float(s[E_ACCEL]) > 0.0)
		ok("ENEMY_STATS[%s] turn_rate > 0" % key, float(s[E_TURN]) > 0.0)
	# Carriers are the sensor-blind hulls — they rely on their escorts.
	approx("enemy carrier is sensor-blind",
		float(TV.ENEMY_STATS["carrier"][E_DETECT]), 0.0)
	approx("enemy support carrier is sensor-blind",
		float(TV.ENEMY_STATS["support_carrier"][E_DETECT]), 0.0)
	# Enemy capital classes mirror the matching player airframe, class for
	# class (docs/combat-units.md § Enemy Capitals).
	for pair in [["cruiser", "CRUISER"], ["destroyer", "DESTROYER"], ["frigate", "FRIGATE"]]:
		var e: Array = TV.ENEMY_STATS[pair[0]]
		var w: Array = TV.WING_STATS[pair[1]]
		approx("%s speed matches the player %s" % pair,
			float(e[W_SPEED]), float(w[W_SPEED]))
		approx("%s accel matches the player %s" % pair,
			float(e[E_ACCEL]), float(w[W_ACCEL]))
		approx("%s turn_rate matches the player %s" % pair,
			float(e[E_TURN]), float(w[W_TURN]))
		approx("%s detect matches the player %s" % pair,
			float(e[E_DETECT]), float(w[W_DETECT]))
	# Heavier hulls are slower and turn worse than lighter ones.
	ok("a cruiser is slower than a destroyer",
		float(TV.ENEMY_STATS["cruiser"][W_SPEED]) < float(TV.ENEMY_STATS["destroyer"][W_SPEED]))
	ok("a destroyer is slower than a frigate",
		float(TV.ENEMY_STATS["destroyer"][W_SPEED]) < float(TV.ENEMY_STATS["frigate"][W_SPEED]))


# ---------------------------------------------------------------------------
# The integrator now lives in scripts/sim/WingCombat.gd (RefactorPlan Phase 4
# step 8); TacticalView keeps _steer_toward / _rotate_toward as forwarders so
# the ~40 call sites in the sim — and every assertion above — are unchanged.
# These two pin that the forwarder and the module really are the same code.
# ---------------------------------------------------------------------------

func _test_forwarders_reach_the_module(v: Node) -> void:
	approx("_rotate_toward forwards to WingCombat.rotate_toward",
		v._rotate_toward(0.0, 0.9 * PI, 0.2),
		WingCombat.rotate_toward(v, 0.0, 0.9 * PI, 0.2), 0.0)

	# Same unit state, same destination, same delta, through both entry points.
	var a = _mover(100.0, 200.0, 2.0)
	var b = _mover(100.0, 200.0, 2.0)
	for _i in 5:
		v._steer_toward(a, Vector2(900.0, 700.0), 0.1)
		WingCombat.steer_toward(v, b, Vector2(900.0, 700.0), 0.1)
	approx("_steer_toward forwards bit-for-bit (x)", a.position.x, b.position.x, 0.0)
	approx("_steer_toward forwards bit-for-bit (y)", a.position.y, b.position.y, 0.0)
	approx("…and leaves the same heading", a.facing, b.facing, 0.0)


# _pursuit_aim_point had no coverage at all before the step-8 move. Pinned
# against a stationary target so the lead term drops out and only the
# perpendicular break-off geometry is left.
func _test_pursuit_aim_point_geometry(v: Node) -> void:
	var attacker = _mover(100.0, 200.0, 2.0)
	var target = _mover(0.0, 0.0, 0.0)
	target.position = Vector2(1000.0, 0.0)

	# d = 1000 → offset_dist = clampf(70 - 350, 14, 55) = 14, the long-range
	# floor; perp of (+x) is (+y), and `side` flips which way the pass breaks.
	var right: Vector2 = v._pursuit_aim_point(attacker, target,  1.0)
	var left:  Vector2 = v._pursuit_aim_point(attacker, target, -1.0)
	approx("a stationary target contributes no lead", right.x, 1000.0)
	approx("the long-range offset bottoms out at 14 px", right.y, 14.0)
	approx("…and mirrors for the other flight parity", left.y, -14.0)

	# Close in the offset grows to the 55 px ceiling so the attacker arcs past
	# instead of ramming: clampf(70 - 40 * 0.35, 14, 55) = 55.
	target.position = Vector2(40.0, 0.0)
	var close_in: Vector2 = v._pursuit_aim_point(attacker, target, 1.0)
	approx("close in, the offset hits the 55 px ceiling", close_in.y, 55.0)

	# Inside the 0.5 px window the offset is skipped entirely.
	target.position = attacker.position
	var on_top: Vector2 = v._pursuit_aim_point(attacker, target, 1.0)
	approx("on top of the target the aim point is the target",
		on_top.distance_to(attacker.position), 0.0)
