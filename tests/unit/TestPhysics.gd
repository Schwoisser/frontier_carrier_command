extends "res://tests/TestBase.gd"


func _init() -> void:
	super("Physics")


func run() -> void:
	_test_rotate_toward_within_step()
	_test_rotate_toward_clamped_step()
	_test_rotate_toward_wraparound_short_path()
	_test_rotate_toward_zero_step()
	_test_rotate_toward_symmetric()
	_test_velocity_ramp_one_frame()
	_test_velocity_ramp_clamped_to_speed()
	_test_turn_rate_limit_during_steer()
	_test_momentum_carries_through_turn()
	_test_separation_pushes_overlapping_pair()
	_test_separation_skips_stationary_units()
	_test_wing_stats_table_integrity()
	_test_enemy_stats_table_integrity()


# ---------------------------------------------------------------------------
# Mirrors of TacticalView.gd constants
# ---------------------------------------------------------------------------
const WING_STATS := {
	"SCOUT":         [230.0, 0.25, 0.20,  90.0, 700.0, 4.00 ],
	"FIGHTER":       [175.0, 0.55, 0.30, 120.0, 500.0, 3.50 ],
	"HEAVY_FIGHTER": [145.0, 0.72, 0.38, 140.0, 380.0, 3.00 ],
	"BOMBER":        [115.0, 1.30, 0.18, 105.0, 220.0, 1.80 ],
	"GUNSHIP":       [105.0, 0.65, 0.52, 130.0, 220.0, 2.20 ],
	"SHUTTLE":       [135.0, 0.10, 0.20,  60.0, 280.0, 2.50 ],
	"RECON":         [260.0, 0.28, 0.18, 100.0, 700.0, 4.00 ],
	"FRIGATE":       [ 90.0, 0.55, 0.40, 155.0,  60.0, 0.70 ],
	"DESTROYER":     [ 70.0, 0.72, 0.58, 175.0,  40.0, 0.50 ],
	"CRUISER":       [ 45.0, 1.10, 0.76, 205.0,  25.0, 0.35 ],
}

const ENEMY_STATS := {
	"carrier":   [  0.0, 0.90, 0.85, 180.0,   0.0,  10.0,   0.0, 0.15 ],
	"cruiser":   [ 35.0, 0.80, 0.65, 220.0, 320.0, 100.0,  20.0, 0.30 ],
	"destroyer": [ 85.0, 0.60, 0.40, 155.0, 420.0, 220.0,  90.0, 0.55 ],
	"frigate":   [125.0, 0.40, 0.25, 110.0, 460.0, 350.0, 180.0, 0.85 ],
}


# ---------------------------------------------------------------------------
# Mirror of _rotate_toward
# ---------------------------------------------------------------------------
func _rotate_toward(current: float, target: float, max_step: float) -> float:
	var diff := wrapf(target - current, -PI, PI)
	if absf(diff) <= max_step:
		return target
	return current + signf(diff) * max_step


# Tiny stand-in for TUnit used in physics math
class FakeUnit:
	var position := Vector2.ZERO
	var facing := 0.0
	var velocity := Vector2.ZERO
	var speed := 100.0
	var accel := 200.0
	var turn_rate := 3.0


# Mirror of _steer_toward (no early-out for stationary; caller picks)
func _steer(unit: FakeUnit, dest: Vector2, delta: float) -> void:
	if unit.speed <= 0.0 and unit.accel <= 0.0:
		return
	var diff := dest - unit.position
	var dist := diff.length()
	if dist < 0.5:
		unit.velocity = unit.velocity.move_toward(Vector2.ZERO, unit.accel * delta)
		unit.position += unit.velocity * delta
		return
	var desired_heading := diff.angle()
	unit.facing = _rotate_toward(unit.facing, desired_heading, unit.turn_rate * delta)
	var thrust_dir := Vector2.RIGHT.rotated(unit.facing)
	var desired_vel := thrust_dir * unit.speed
	unit.velocity = unit.velocity.move_toward(desired_vel, unit.accel * delta)
	unit.position += unit.velocity * delta


# ---------------------------------------------------------------------------
# _rotate_toward
# ---------------------------------------------------------------------------
func _test_rotate_toward_within_step() -> void:
	# Step is large enough to reach target.
	approx("rotate_toward reaches target",
		_rotate_toward(0.0, 0.5, 1.0), 0.5)


func _test_rotate_toward_clamped_step() -> void:
	# Step caps the rotation magnitude at max_step. Use 0.9π so the short-path
	# direction is unambiguous (exactly π is symmetric — either sign is valid).
	approx("rotate_toward clamps to max_step",
		_rotate_toward(0.0, 0.9 * PI, 0.2), 0.2)


func _test_rotate_toward_wraparound_short_path() -> void:
	# current = 3.0 rad, target = -3.0 rad. Short path is +0.28 rad (over ±π).
	var got := _rotate_toward(3.0, -3.0, 0.05)
	# Should rotate UP toward π (positive direction), not down through 0.
	ok("rotate_toward picks short path across ±π", got > 3.0)


func _test_rotate_toward_zero_step() -> void:
	# Zero step locks rotation; current == target only when target equals current.
	approx("rotate_toward zero step holds heading",
		_rotate_toward(1.0, 2.0, 0.0), 1.0)


func _test_rotate_toward_symmetric() -> void:
	# Equal-magnitude diff should produce equal-magnitude step in opposite signs.
	var a := _rotate_toward(0.0,  0.5, 0.1)
	var b := _rotate_toward(0.0, -0.5, 0.1)
	approx("rotate_toward symmetric +/-", a + b, 0.0, 0.0001)


# ---------------------------------------------------------------------------
# Velocity / acceleration
# ---------------------------------------------------------------------------
func _test_velocity_ramp_one_frame() -> void:
	# One 0.1s frame at accel=200 toward (1000, 0): velocity.x = 20.
	var u := FakeUnit.new()
	u.speed = 100.0
	u.accel = 200.0
	u.turn_rate = 10.0  # large so heading reaches target instantly
	_steer(u, Vector2(1000.0, 0.0), 0.1)
	approx("velocity ramps linearly with accel*delta", u.velocity.x, 20.0, 0.001)
	approx("no lateral drift at zero heading error", u.velocity.y, 0.0, 0.0001)


func _test_velocity_ramp_clamped_to_speed() -> void:
	# After enough frames, velocity clamps to speed.
	var u := FakeUnit.new()
	u.speed = 100.0
	u.accel = 200.0
	u.turn_rate = 10.0
	for i in 20:
		_steer(u, Vector2(10000.0, 0.0), 0.1)
	approx("velocity clamped to speed", u.velocity.x, 100.0, 0.01)


# ---------------------------------------------------------------------------
# Turn rate limit
# ---------------------------------------------------------------------------
func _test_turn_rate_limit_during_steer() -> void:
	var u := FakeUnit.new()
	u.facing = 0.0
	u.turn_rate = 2.0
	u.speed = 50.0
	u.accel = 200.0
	# Dest at +90° (above unit).
	_steer(u, Vector2(0.0, 1000.0), 0.1)
	approx("facing rotates at turn_rate*delta cap", u.facing, 0.2, 0.001)


# ---------------------------------------------------------------------------
# Momentum
# ---------------------------------------------------------------------------
func _test_momentum_carries_through_turn() -> void:
	# Unit cruising right at 100, then dest flips upward. Momentum keeps x>0.
	var u := FakeUnit.new()
	u.speed = 100.0
	u.accel = 200.0
	u.turn_rate = 1.0
	u.facing = 0.0
	u.velocity = Vector2(100.0, 0.0)
	_steer(u, Vector2(0.0, 1000.0), 0.1)
	ok("momentum carries x velocity through turn", u.velocity.x > 0.0)
	# Heading rotates by turn_rate*delta = 0.1 rad — barely above zero.
	approx("facing rotates exactly turn_rate*delta", u.facing, 0.1, 0.001)


# ---------------------------------------------------------------------------
# Separation
# ---------------------------------------------------------------------------
# Mirror of separation push: nudge magnitude == (min_d - d) clamped, applied
# as a velocity delta limited to speed*0.6*delta*4.0.
func _apply_pair_separation(a_pos: Vector2, b_pos: Vector2,
		ra: float, rb: float, speed: float, delta: float) -> Vector2:
	var off := a_pos - b_pos
	var d := off.length()
	var min_d := ra + rb
	if d <= 0.01 or d >= min_d:
		return Vector2.ZERO
	var nudge := off.normalized() * (min_d - d)
	var max_push := speed * 0.6
	return nudge.limit_length(max_push * delta * 4.0)


func _test_separation_pushes_overlapping_pair() -> void:
	# Two wings 5 units apart, both radius 18 → should push apart along +x.
	var nudge := _apply_pair_separation(
		Vector2(5.0, 0.0), Vector2(0.0, 0.0),
		18.0, 18.0, 175.0, 0.05)
	ok("nudge non-zero for overlapping units", nudge.length() > 0.0)
	ok("nudge directed along separation axis", nudge.x > 0.0)
	approx("nudge has zero lateral component", nudge.y, 0.0, 0.0001)


func _test_separation_skips_stationary_units() -> void:
	# Stationary units (speed 0) should produce zero push (caller filters).
	# We assert by computing the cap: speed*0.6*delta*4 = 0 → limit_length(0) = ZERO.
	var nudge := _apply_pair_separation(
		Vector2(5.0, 0.0), Vector2(0.0, 0.0),
		18.0, 18.0, 0.0, 0.05)
	approx("zero-speed unit gets zero push", nudge.length(), 0.0, 0.0001)


# ---------------------------------------------------------------------------
# Stat-table integrity
# ---------------------------------------------------------------------------
func _test_wing_stats_table_integrity() -> void:
	for key: String in WING_STATS:
		var s: Array = WING_STATS[key]
		ok("WING_STATS[%s] has 6 fields" % key, s.size() == 6)
		var accel: float = s[4]
		var turn: float = s[5]
		ok("WING_STATS[%s] accel > 0" % key, accel > 0.0)
		ok("WING_STATS[%s] turn_rate > 0" % key, turn > 0.0)


func _test_enemy_stats_table_integrity() -> void:
	for key: String in ENEMY_STATS:
		var s: Array = ENEMY_STATS[key]
		ok("ENEMY_STATS[%s] has 8 fields" % key, s.size() == 8)
		var accel: float = s[6]
		var turn: float = s[7]
		# carrier has accel 0 (stationary) but must still have a turn_rate.
		if key == "carrier":
			approx("carrier accel zero", accel, 0.0)
		else:
			ok("ENEMY_STATS[%s] accel > 0" % key, accel > 0.0)
		ok("ENEMY_STATS[%s] turn_rate > 0" % key, turn > 0.0)
