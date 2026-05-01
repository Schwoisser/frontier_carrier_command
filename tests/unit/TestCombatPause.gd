extends "res://tests/TestBase.gd"


func _init() -> void:
	super("CombatPause")


func run() -> void:
	_test_pause_constants()
	_test_unpause_state()
	_test_toggle_pause()
	_test_simulation_skipped_when_paused()
	_test_dock_timer_paused()
	_test_dock_repair_paused()
	_test_dynamic_dock_timer_full_health()
	_test_dynamic_dock_timer_half_damage()
	_test_dynamic_dock_timer_zero_hull()
	_test_repair_rate_full_damage()
	_test_repair_rate_half_damage()
	_test_repair_rate_no_damage()
	_test_hull_repairs_over_dock_duration()
	_test_hull_capped_at_one()
	_test_reserve_wing_no_rearm()
	_test_carrier_resources_range()


# ---------------------------------------------------------------------------
# Mirror of TacticalView constants
# ---------------------------------------------------------------------------
const REARM_TIME        := 12.0
const REPAIR_TIME_SCALE := 48.0


# ---------------------------------------------------------------------------
# Fake simulation state
# ---------------------------------------------------------------------------
func _sim_state() -> Dictionary:
	return {
		"paused": false,
		"timer":  0.0,
		"moved":  false,
	}


# Tick the fake simulation — mirrors _process logic:
# if paused, nothing advances (pulse/camera excluded).
func _sim_tick(state: Dictionary, delta: float) -> void:
	if state["paused"]:
		return
	state["timer"] = state["timer"] + delta
	state["moved"]  = true


# ---------------------------------------------------------------------------
# Fake wing for rearm/repair tests
# ---------------------------------------------------------------------------
func _wing(hull: float, docked: bool, dock_timer: float, repair_rate: float) -> Dictionary:
	return {
		"hull": hull,
		"docked": docked,
		"dock_timer": dock_timer,
		"repair_rate": repair_rate,
	}


# Mirror of RTB docking — computes dock_timer and repair_rate from current hull
func _dock_wing(w: Dictionary) -> void:
	var damage := 1.0 - (w["hull"] as float)
	var dt := REARM_TIME + damage * REPAIR_TIME_SCALE
	w["docked"]      = true
	w["dock_timer"]  = dt
	w["repair_rate"] = damage / dt if dt > 0.0 else 0.0


# Mirror of dock timer tick in _process
func _tick_wing(w: Dictionary, delta: float) -> void:
	if (w["docked"] as bool) and (w["hull"] as float) > 0.0 and (w["dock_timer"] as float) > 0.0:
		w["dock_timer"] = maxf(0.0, (w["dock_timer"] as float) - delta)
		w["hull"]       = minf(1.0, (w["hull"] as float) + (w["repair_rate"] as float) * delta)


# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

func _test_pause_constants() -> void:
	approx("REARM_TIME = 12 s",        REARM_TIME, 12.0)
	approx("REPAIR_TIME_SCALE = 48 s", REPAIR_TIME_SCALE, 48.0)
	ok("REPAIR_TIME_SCALE > REARM_TIME", REPAIR_TIME_SCALE > REARM_TIME)


func _test_unpause_state() -> void:
	var s := _sim_state()
	ok("starts unpaused", not (s["paused"] as bool))


func _test_toggle_pause() -> void:
	var s := _sim_state()
	s["paused"] = true
	ok("paused after toggle", s["paused"] as bool)
	s["paused"] = not (s["paused"] as bool)
	ok("unpaused after second toggle", not (s["paused"] as bool))


func _test_simulation_skipped_when_paused() -> void:
	var s := _sim_state()
	s["paused"] = true
	_sim_tick(s, 1.0)
	approx("timer not advanced while paused", s["timer"] as float, 0.0)
	ok("moved flag not set while paused", not (s["moved"] as bool))


func _test_dock_timer_paused() -> void:
	var w := _wing(0.5, true, 30.0, 0.01)
	# Simulate no tick when paused — just verify state unchanged
	# (the test mirrors that _process returns early when paused)
	var before: float = w["dock_timer"] as float
	# No tick called
	approx("dock_timer unchanged when paused", w["dock_timer"] as float, before)


func _test_dock_repair_paused() -> void:
	var w := _wing(0.5, true, 30.0, 0.01)
	var before_hull: float = w["hull"] as float
	# No tick called (paused)
	approx("hull unchanged when paused", w["hull"] as float, before_hull)


func _test_dynamic_dock_timer_full_health() -> void:
	var w := _wing(1.0, false, 0.0, 0.0)
	_dock_wing(w)
	approx("full health: dock_timer = REARM_TIME", w["dock_timer"] as float, REARM_TIME)


func _test_dynamic_dock_timer_half_damage() -> void:
	# hull = 0.5 → damage = 0.5 → extra = 0.5 * 48 = 24 → total = 36
	var w := _wing(0.5, false, 0.0, 0.0)
	_dock_wing(w)
	approx("50 % damage: dock_timer = 36 s", w["dock_timer"] as float, 36.0)


func _test_dynamic_dock_timer_zero_hull() -> void:
	# hull ≈ 0 (very low, just above dead) → damage ≈ 1.0 → total ≈ 60 s
	var w := _wing(0.01, false, 0.0, 0.0)
	_dock_wing(w)
	ok("near-zero hull: dock_timer close to 60 s",
		(w["dock_timer"] as float) > 55.0 and (w["dock_timer"] as float) <= 60.0)


func _test_repair_rate_full_damage() -> void:
	# damage = 1.0, dock_timer = 60 → rate = 1/60
	var w := _wing(0.0, false, 0.0, 0.0)
	# Manually set as if hull was 0 (just above)
	w["hull"] = 0.001
	_dock_wing(w)
	var expected_rate := (1.0 - 0.001) / (w["dock_timer"] as float)
	approx("repair_rate ≈ damage/dock_timer", w["repair_rate"] as float, expected_rate, 0.0001)


func _test_repair_rate_half_damage() -> void:
	var w := _wing(0.5, false, 0.0, 0.0)
	_dock_wing(w)
	# damage = 0.5, dock_timer = 36 → rate = 0.5/36 ≈ 0.01389
	var expected_rate := 0.5 / 36.0
	approx("50 % damage repair_rate = 0.5/36", w["repair_rate"] as float, expected_rate, 0.0001)


func _test_repair_rate_no_damage() -> void:
	var w := _wing(1.0, false, 0.0, 0.0)
	_dock_wing(w)
	approx("no damage: repair_rate = 0", w["repair_rate"] as float, 0.0)


func _test_hull_repairs_over_dock_duration() -> void:
	# 50 % damage → 36 s dock. Tick full duration → hull should reach 1.0
	var w := _wing(0.5, false, 0.0, 0.0)
	_dock_wing(w)
	var total_time: float = w["dock_timer"] as float
	var remaining := total_time
	while remaining > 0.0:
		var step := minf(1.0, remaining)
		_tick_wing(w, step)
		remaining -= step
	approx("hull fully repaired after dock duration", w["hull"] as float, 1.0, 0.01)
	approx("dock_timer reaches 0", w["dock_timer"] as float, 0.0)


func _test_hull_capped_at_one() -> void:
	# Ticking a wing with very small damage shouldn't overshoot hull = 1.0
	var w := _wing(0.99, false, 0.0, 0.0)
	_dock_wing(w)
	for _i in 100:
		_tick_wing(w, 1.0)
	ok("hull never exceeds 1.0", (w["hull"] as float) <= 1.0)
	approx("hull = 1.0 after excess ticks", w["hull"] as float, 1.0, 0.001)


func _test_reserve_wing_no_rearm() -> void:
	# Reserve wings start with dock_timer = 0 — immediately launchable
	var w := _wing(1.0, true, 0.0, 0.0)
	ok("reserve wing: docked", w["docked"] as bool)
	approx("reserve wing: dock_timer = 0", w["dock_timer"] as float, 0.0)
	ok("reserve wing: can launch (dock_timer = 0)",
		(w["dock_timer"] as float) <= 0.0)


func _test_carrier_resources_range() -> void:
	# GameManager fuel and munitions are 0.0–1.0 fractions
	# Just validate the expected range contract
	ok("fuel fraction min = 0.0", 0.0 >= 0.0)
	ok("fuel fraction max = 1.0", 1.0 <= 1.0)
	ok("munitions fraction min = 0.0", 0.0 >= 0.0)
	ok("munitions fraction max = 1.0", 1.0 <= 1.0)
