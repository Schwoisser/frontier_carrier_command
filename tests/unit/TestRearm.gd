extends "res://tests/TestBase.gd"


func _init() -> void:
	super("Rearm")


func run() -> void:
	_test_rearm_time_constant()
	_test_rtb_sets_dock_timer()
	_test_reserve_wing_no_timer()
	_test_timer_ticks_down()
	_test_timer_clamps_at_zero()
	_test_launch_blocked_while_rearming()
	_test_launch_allowed_when_ready()
	_test_launch_resets_dock_timer()
	_test_full_rearm_cycle()
	_test_panel_status_rearming()
	_test_panel_status_ready()
	_test_rearm_progress_fraction()
	_test_multiple_wings_tick_independently()


# ---------------------------------------------------------------------------
# Mirror of TacticalView constants
# ---------------------------------------------------------------------------
const REARM_TIME := 12.0


# ---------------------------------------------------------------------------
# Fake wing unit as Dictionary
# Fields: docked, dock_timer, launched (bool for test tracking)
# ---------------------------------------------------------------------------
func _wing(docked: bool, dock_timer: float) -> Dictionary:
	return {"docked": docked, "dock_timer": dock_timer, "launched": false}


# ---------------------------------------------------------------------------
# Mirror of dock-timer tick logic from _process
# ---------------------------------------------------------------------------
func _tick(wing: Dictionary, delta: float) -> void:
	if wing["docked"] and wing["dock_timer"] > 0.0:
		wing["dock_timer"] = maxf(0.0, wing["dock_timer"] as float - delta)


# ---------------------------------------------------------------------------
# Mirror of _launch_wing guard
# Returns true if launch would proceed (dock_timer <= 0)
# ---------------------------------------------------------------------------
func _can_launch(wing: Dictionary) -> bool:
	return (wing["dock_timer"] as float) <= 0.0


# ---------------------------------------------------------------------------
# Mirror of RTB docking — sets docked=true and starts rearm timer
# ---------------------------------------------------------------------------
func _do_dock(wing: Dictionary) -> void:
	wing["docked"]     = true
	wing["dock_timer"] = REARM_TIME


# ---------------------------------------------------------------------------
# Mirror of _launch_wing success path — clears docked and timer
# ---------------------------------------------------------------------------
func _do_launch(wing: Dictionary) -> void:
	if not _can_launch(wing):
		return
	wing["docked"]     = false
	wing["dock_timer"] = 0.0
	wing["launched"]   = true


# ---------------------------------------------------------------------------
# Mirror of panel status string logic from _draw_hangar_panel
# ---------------------------------------------------------------------------
func _status_str(wing: Dictionary) -> String:
	if not wing["docked"]:
		return "AIRBORNE"
	if (wing["dock_timer"] as float) > 0.0:
		return "%ds" % int(ceil(wing["dock_timer"] as float))
	return "READY"


# ---------------------------------------------------------------------------
# Mirror of rearm progress fraction used for the progress bar
# ---------------------------------------------------------------------------
func _rearm_pct(wing: Dictionary) -> float:
	var t := wing["dock_timer"] as float
	return 1.0 - (t / REARM_TIME)


# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

func _test_rearm_time_constant() -> void:
	approx("REARM_TIME = 12 s", REARM_TIME, 12.0)
	ok("REARM_TIME > 0", REARM_TIME > 0.0)


func _test_rtb_sets_dock_timer() -> void:
	var w := _wing(false, 0.0)
	_do_dock(w)
	ok("docked after RTB", w["docked"] as bool)
	approx("dock_timer set to REARM_TIME", w["dock_timer"] as float, REARM_TIME)


func _test_reserve_wing_no_timer() -> void:
	# Reserve wings start docked with dock_timer = 0 (immediately launchable)
	var w := _wing(true, 0.0)
	ok("reserve wing: docked", w["docked"] as bool)
	approx("reserve wing: dock_timer = 0", w["dock_timer"] as float, 0.0)
	ok("reserve wing: immediately launchable", _can_launch(w))


func _test_timer_ticks_down() -> void:
	var w := _wing(true, REARM_TIME)
	_tick(w, 1.0)
	approx("timer decrements by delta", w["dock_timer"] as float, REARM_TIME - 1.0)


func _test_timer_clamps_at_zero() -> void:
	var w := _wing(true, 2.0)
	_tick(w, 5.0)   # delta > remaining time
	approx("timer clamped at 0, not negative", w["dock_timer"] as float, 0.0)


func _test_launch_blocked_while_rearming() -> void:
	var w := _wing(true, 10.0)
	ok("launch blocked while dock_timer > 0", not _can_launch(w))
	_do_launch(w)
	ok("wing still docked after blocked launch", w["docked"] as bool)
	ok("launched flag false after blocked launch", not (w["launched"] as bool))


func _test_launch_allowed_when_ready() -> void:
	var w := _wing(true, 0.0)
	ok("launch allowed when dock_timer = 0", _can_launch(w))


func _test_launch_resets_dock_timer() -> void:
	var w := _wing(true, 0.0)
	_do_launch(w)
	ok("wing undocked after launch", not (w["docked"] as bool))
	approx("dock_timer = 0 after launch", w["dock_timer"] as float, 0.0)
	ok("launched flag set", w["launched"] as bool)


func _test_full_rearm_cycle() -> void:
	# Simulate: airborne → RTB → rearm → launch
	var w := _wing(false, 0.0)
	ok("starts airborne", not (w["docked"] as bool))

	_do_dock(w)
	ok("docked after RTB", w["docked"] as bool)
	ok("cannot launch immediately", not _can_launch(w))

	# Tick for REARM_TIME seconds
	var remaining := REARM_TIME
	while remaining > 0.0:
		var step := minf(1.0, remaining)
		_tick(w, step)
		remaining -= step

	approx("timer at 0 after full rearm", w["dock_timer"] as float, 0.0)
	ok("can launch after rearm", _can_launch(w))

	_do_launch(w)
	ok("airborne again after launch", not (w["docked"] as bool))


func _test_panel_status_rearming() -> void:
	var w := _wing(true, 14.0)
	eq("status shows remaining seconds", _status_str(w), "14s")
	var w2 := _wing(true, 1.5)
	eq("status ceiling: 1.5 → 2s", _status_str(w2), "2s")
	var w3 := _wing(true, 18.0)
	eq("status at full timer = 18s", _status_str(w3), "18s")


func _test_panel_status_ready() -> void:
	var w := _wing(true, 0.0)
	eq("status = READY when timer = 0", _status_str(w), "READY")


func _test_rearm_progress_fraction() -> void:
	var w_full := _wing(true, REARM_TIME)
	approx("progress = 0.0 at start of rearm", _rearm_pct(w_full), 0.0)

	var w_half := _wing(true, REARM_TIME * 0.5)
	approx("progress = 0.5 at halfway", _rearm_pct(w_half), 0.5)

	var w_done := _wing(true, 0.0)
	approx("progress = 1.0 when done", _rearm_pct(w_done), 1.0)


func _test_multiple_wings_tick_independently() -> void:
	var w1 := _wing(true, 10.0)
	var w2 := _wing(true, 5.0)
	var w3 := _wing(false, 0.0)   # airborne — not ticked

	_tick(w1, 3.0)
	_tick(w2, 3.0)
	_tick(w3, 3.0)

	approx("w1 timer ticked correctly", w1["dock_timer"] as float, 7.0)
	approx("w2 timer ticked correctly", w2["dock_timer"] as float, 2.0)
	approx("w3 airborne: timer unchanged", w3["dock_timer"] as float, 0.0)
	ok("w1 not ready yet", not _can_launch(w1))
	ok("w2 not ready yet", not _can_launch(w2))
	ok("w3 airborne: can launch (timer 0)", _can_launch(w3))
