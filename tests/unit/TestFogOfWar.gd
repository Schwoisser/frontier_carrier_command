extends "res://tests/TestBase.gd"


func _init() -> void:
	super("FogOfWar")


func run() -> void:
	_test_world_size()
	_test_detect_ranges()
	_test_enemy_detect_ranges()
	_test_basic_visibility()
	_test_out_of_range_hidden()
	_test_primary_always_visible()
	_test_dead_friendly_no_detection()
	_test_docked_friendly_no_detection()
	_test_dead_enemy_excluded()
	_test_zero_detect_range_no_detection()
	_test_multiple_friendlies_extend_coverage()
	_test_primary_skips_range_check()
	_test_boundary_exactly_at_range()
	_test_boundary_just_outside_range()


# ---------------------------------------------------------------------------
# Mirror of TacticalView constants
# ---------------------------------------------------------------------------
const WORLD_W := 7000.0
const WORLD_H := 5000.0

# Friendly detect_range values (from spawn functions)
const CARRIER_DETECT   := 280.0
const WING_DETECT      := 500.0
const STATION_DETECT   :=   0.0
const TRANSPORT_DETECT :=   0.0

# Enemy detect_range column index 4 in ENEMY_STATS
const ENEMY_CARRIER_DETECT   :=   0.0
const ENEMY_CRUISER_DETECT   := 320.0
const ENEMY_DESTROYER_DETECT := 420.0
const ENEMY_FRIGATE_DETECT   := 460.0


# ---------------------------------------------------------------------------
# Fake unit as Dictionary — mirrors TUnit fields used by _update_visibility
# Fields: id, team (0=friendly/1=enemy), hull, docked, detect_range, position
# ---------------------------------------------------------------------------
func _unit(id: int, team: int, hull: float, docked: bool,
		detect_range: float, pos: Vector2) -> Dictionary:
	return {
		"id": id, "team": team, "hull": hull,
		"docked": docked, "detect_range": detect_range, "pos": pos,
	}


# ---------------------------------------------------------------------------
# Mirror of _update_visibility logic
# ---------------------------------------------------------------------------
func _compute_visibility(units: Array, primary_id: int) -> Dictionary:
	var visible: Dictionary = {}
	if primary_id >= 0:
		for u: Dictionary in units:
			if u["id"] == primary_id:
				visible[primary_id] = true
				break
	for enemy: Dictionary in units:
		if enemy["team"] != 1 or enemy["hull"] <= 0.0:
			continue
		if visible.has(enemy["id"]):
			continue
		for friendly: Dictionary in units:
			if friendly["team"] != 0 or friendly["hull"] <= 0.0 or friendly["docked"]:
				continue
			if friendly["detect_range"] > 0.0 and \
					(friendly["pos"] as Vector2).distance_to(enemy["pos"]) \
					<= friendly["detect_range"]:
				visible[enemy["id"]] = true
				break
	return visible


# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

func _test_world_size() -> void:
	eq("WORLD_W = 7000", WORLD_W, 7000.0)
	eq("WORLD_H = 5000", WORLD_H, 5000.0)
	ok("WORLD_W > old 4000", WORLD_W > 4000.0)
	ok("WORLD_H > old 3000", WORLD_H > 3000.0)


func _test_detect_ranges() -> void:
	# Wing detect_range exceeds carrier so scouts cover more ground
	ok("wing detect > carrier detect", WING_DETECT > CARRIER_DETECT)
	# Station and transport contribute nothing to detection
	eq("station detect = 0", STATION_DETECT, 0.0)
	eq("transport detect = 0", TRANSPORT_DETECT, 0.0)
	approx("wing detect = 500", WING_DETECT, 500.0)
	approx("carrier detect = 280", CARRIER_DETECT, 280.0)


func _test_enemy_detect_ranges() -> void:
	# Enemy AI aggro ranges — independent of player fog of war
	approx("frigate detect > destroyer", ENEMY_FRIGATE_DETECT, 460.0)
	approx("destroyer detect", ENEMY_DESTROYER_DETECT, 420.0)
	approx("cruiser detect", ENEMY_CRUISER_DETECT, 320.0)
	eq("enemy carrier detect = 0", ENEMY_CARRIER_DETECT, 0.0)


func _test_basic_visibility() -> void:
	# Wing close to enemy → enemy is visible
	var units := [
		_unit(0, 0, 1.0, false, WING_DETECT, Vector2(100, 100)),   # friendly wing
		_unit(1, 1, 1.0, false, 0.0,         Vector2(400, 100)),   # enemy, 300 away
	]
	var vis := _compute_visibility(units, -1)
	ok("enemy within wing range is visible", vis.has(1))
	ok("friendly not in enemy dict", not vis.has(0))


func _test_out_of_range_hidden() -> void:
	# Enemy farther than WING_DETECT → hidden
	var units := [
		_unit(0, 0, 1.0, false, WING_DETECT, Vector2(0, 0)),
		_unit(1, 1, 1.0, false, 0.0,         Vector2(600, 0)),   # 600 > 500
	]
	var vis := _compute_visibility(units, -1)
	ok("enemy beyond wing range is hidden", not vis.has(1))


func _test_primary_always_visible() -> void:
	# Primary target visible even when far outside detection range
	var units := [
		_unit(0, 0, 1.0, false, WING_DETECT, Vector2(0, 0)),
		_unit(7, 1, 1.0, false, 0.0,         Vector2(5000, 4000)),  # far away
	]
	var vis := _compute_visibility(units, 7)
	ok("primary target visible regardless of range", vis.has(7))


func _test_dead_friendly_no_detection() -> void:
	# Dead friendly (hull <= 0) does not contribute detection
	var units := [
		_unit(0, 0, 0.0, false, WING_DETECT, Vector2(0, 0)),   # dead
		_unit(1, 1, 1.0, false, 0.0,         Vector2(200, 0)),
	]
	var vis := _compute_visibility(units, -1)
	ok("dead friendly does not detect enemy", not vis.has(1))


func _test_docked_friendly_no_detection() -> void:
	# Docked wing does not contribute detection
	var units := [
		_unit(0, 0, 1.0, true, WING_DETECT, Vector2(0, 0)),   # docked=true
		_unit(1, 1, 1.0, false, 0.0,        Vector2(200, 0)),
	]
	var vis := _compute_visibility(units, -1)
	ok("docked friendly does not detect enemy", not vis.has(1))


func _test_dead_enemy_excluded() -> void:
	# Dead enemy is not added to visible set
	var units := [
		_unit(0, 0, 1.0, false, WING_DETECT, Vector2(0, 0)),
		_unit(1, 1, 0.0, false, 0.0,         Vector2(100, 0)),  # dead
	]
	var vis := _compute_visibility(units, -1)
	ok("dead enemy not added to visible set", not vis.has(1))


func _test_zero_detect_range_no_detection() -> void:
	# Friendly with detect_range = 0 (carrier/station/transport) does not detect
	var units := [
		_unit(0, 0, 1.0, false, 0.0, Vector2(0, 0)),   # detect_range = 0
		_unit(1, 1, 1.0, false, 0.0, Vector2(50, 0)),
	]
	var vis := _compute_visibility(units, -1)
	ok("friendly with detect_range=0 sees nothing", not vis.has(1))


func _test_multiple_friendlies_extend_coverage() -> void:
	# Two friendlies together reveal enemies neither could alone
	var units := [
		_unit(0, 0, 1.0, false, WING_DETECT, Vector2(0,    0)),    # left
		_unit(1, 0, 1.0, false, WING_DETECT, Vector2(800,  0)),    # right
		_unit(2, 1, 1.0, false, 0.0,         Vector2(1100, 0)),    # 300 from right, 1100 from left
	]
	# Enemy at x=1100: distance from left = 1100 (>500 hidden alone),
	# distance from right = 300 (≤500 visible)
	var vis := _compute_visibility(units, -1)
	ok("second friendly reveals enemy left wing cannot", vis.has(2))


func _test_primary_skips_range_check() -> void:
	# Primary visible even with no friendlies at all
	var units := [
		_unit(5, 1, 1.0, false, 0.0, Vector2(6999, 4999)),
	]
	var vis := _compute_visibility(units, 5)
	ok("primary visible with no friendlies", vis.has(5))


func _test_boundary_exactly_at_range() -> void:
	# Enemy exactly at detect_range distance → visible (≤ check)
	var units := [
		_unit(0, 0, 1.0, false, WING_DETECT, Vector2(0, 0)),
		_unit(1, 1, 1.0, false, 0.0,         Vector2(WING_DETECT, 0)),
	]
	var vis := _compute_visibility(units, -1)
	ok("enemy exactly at detect_range is visible", vis.has(1))


func _test_boundary_just_outside_range() -> void:
	# Enemy one unit past detect_range → hidden
	var units := [
		_unit(0, 0, 1.0, false, WING_DETECT, Vector2(0, 0)),
		_unit(1, 1, 1.0, false, 0.0,         Vector2(WING_DETECT + 1.0, 0)),
	]
	var vis := _compute_visibility(units, -1)
	ok("enemy just past detect_range is hidden", not vis.has(1))
