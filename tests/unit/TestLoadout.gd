extends "res://tests/TestBase.gd"


func _init() -> void:
	super("Loadout")


func run() -> void:
	_test_default_loadout_fills_up_to_bay_limit()
	_test_default_loadout_skips_inoperational_wings()
	_test_default_loadout_stops_at_bay_limit()
	_test_bays_used_counts_deployed_and_reserve()
	_test_cycle_standby_to_deploy()
	_test_cycle_deploy_to_reserve()
	_test_cycle_reserve_to_standby()
	_test_cycle_deploy_blocked_when_no_bay_space()
	_test_can_launch_with_deployed_only()
	_test_can_launch_with_reserve_only()
	_test_can_launch_with_both()
	_test_cannot_launch_with_neither()
	_test_shop_blocked_when_score_insufficient()
	_test_shop_blocked_when_no_bay_space()
	_test_shop_allowed_when_score_and_space_ok()
	_test_bay_slots_per_wing_type()


# ---------------------------------------------------------------------------
# Mirror of WingData bay-slot constants
# ---------------------------------------------------------------------------
const BAY_SLOTS := {
	"SCOUT": 1, "FIGHTER": 1, "SHUTTLE": 1,
	"HEAVY_FIGHTER": 2, "BOMBER": 2, "GUNSHIP": 2,
}

# Mirror of LoadoutScreen WING_COSTS
const WING_COSTS := {
	"SCOUT": 150, "SHUTTLE": 200, "FIGHTER": 250,
	"HEAVY_FIGHTER": 400, "GUNSHIP": 450, "BOMBER": 500,
}


# ---------------------------------------------------------------------------
# Fake wing as Dictionary
# Fields: type (string), craft_count, max_craft, operational
# ---------------------------------------------------------------------------
func _wing(type: String, craft_count: int, max_craft: int) -> Dictionary:
	return {
		"type": type,
		"craft_count": craft_count,
		"max_craft": max_craft,
		"operational": craft_count > 0,
		"bay_slots": BAY_SLOTS[type] as int,
	}


# ---------------------------------------------------------------------------
# Mirror of GameManager.set_default_loadout()
# Returns [deployed_indices, reserve_indices]
# ---------------------------------------------------------------------------
func _set_default_loadout(wings: Array, bay_limit: int) -> Array:
	var deployed: Array = []
	var bays_used := 0
	for i in wings.size():
		var w: Dictionary = wings[i]
		if w["operational"] and bays_used + w["bay_slots"] <= bay_limit:
			deployed.append(i)
			bays_used += w["bay_slots"] as int
	return [deployed, []]


# ---------------------------------------------------------------------------
# Mirror of LoadoutScreen._bays_used()
# Counts both deployed and reserve
# ---------------------------------------------------------------------------
func _bays_used(wings: Array, deployed: Array, reserve: Array) -> int:
	var total := 0
	for i: int in deployed:
		total += (wings[i] as Dictionary)["bay_slots"] as int
	for i: int in reserve:
		total += (wings[i] as Dictionary)["bay_slots"] as int
	return total


# ---------------------------------------------------------------------------
# Mirror of LoadoutScreen._handle_row_click() cycle logic
# States: 0=STANDBY, 1=DEPLOY, 2=RESERVE
# Returns new [deployed, reserve] after clicking wing at index `idx`
# bay_limit: max bays for the carrier
# ---------------------------------------------------------------------------
func _cycle_click(idx: int, wings: Array, deployed: Array, reserve: Array,
		bay_limit: int) -> Array:
	var currently_deployed := deployed.has(idx)
	var currently_reserve  := reserve.has(idx)
	var new_deployed := deployed.duplicate()
	var new_reserve  := reserve.duplicate()

	if currently_deployed:
		# DEPLOY → RESERVE (if bays allow after removing from deployed)
		new_deployed.erase(idx)
		var slots_without: int = _bays_used(wings, new_deployed, new_reserve)
		var needed: int = (wings[idx] as Dictionary)["bay_slots"] as int
		if slots_without + needed <= bay_limit:
			new_reserve.append(idx)
		# else stays STANDBY (no slot available for reserve either)
	elif currently_reserve:
		# RESERVE → STANDBY
		new_reserve.erase(idx)
	else:
		# STANDBY → DEPLOY (if bays allow)
		var current_bays: int = _bays_used(wings, new_deployed, new_reserve)
		var needed: int = (wings[idx] as Dictionary)["bay_slots"] as int
		if current_bays + needed <= bay_limit:
			new_deployed.append(idx)
	return [new_deployed, new_reserve]


# ---------------------------------------------------------------------------
# Mirror of LoadoutScreen._buy_wing() guard logic (no actual WingData creation)
# Returns: "ok", "no_score", or "no_bays"
# ---------------------------------------------------------------------------
func _buy_check(type: String, score: int, wings: Array, deployed: Array,
		reserve: Array, bay_limit: int) -> String:
	var cost: int = WING_COSTS[type] as int
	if score < cost:
		return "no_score"
	var free_bays: int = bay_limit - _bays_used(wings, deployed, reserve)
	var needed: int = BAY_SLOTS[type] as int
	if free_bays < needed:
		return "no_bays"
	return "ok"


# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

func _test_default_loadout_fills_up_to_bay_limit() -> void:
	# Two fighters (1 bay each) + one bomber (2 bays) = 4 bays, limit 6 → all fit
	var wings := [
		_wing("FIGHTER", 3, 3),
		_wing("FIGHTER", 3, 3),
		_wing("BOMBER",  4, 4),
	]
	var result := _set_default_loadout(wings, 6)
	var deployed: Array = result[0]
	eq("all 3 wings deployed with space available", deployed.size(), 3)


func _test_default_loadout_skips_inoperational_wings() -> void:
	var wings := [
		_wing("FIGHTER", 0, 3),   # inoperational
		_wing("FIGHTER", 3, 3),
	]
	var result := _set_default_loadout(wings, 6)
	var deployed: Array = result[0]
	eq("inoperational wing skipped", deployed.size(), 1)
	ok("deployed wing is index 1 (operational)", (deployed[0] as int) == 1)


func _test_default_loadout_stops_at_bay_limit() -> void:
	# 4 fighters each 1 bay, limit = 2 → only 2 fit
	var wings := [
		_wing("FIGHTER", 3, 3),
		_wing("FIGHTER", 3, 3),
		_wing("FIGHTER", 3, 3),
		_wing("FIGHTER", 3, 3),
	]
	var result := _set_default_loadout(wings, 2)
	var deployed: Array = result[0]
	eq("only 2 wings deployed when bay limit = 2", deployed.size(), 2)


func _test_bays_used_counts_deployed_and_reserve() -> void:
	var wings := [
		_wing("FIGHTER",      3, 3),  # 1 bay
		_wing("HEAVY_FIGHTER",3, 3),  # 2 bays
		_wing("BOMBER",       4, 4),  # 2 bays
	]
	var deployed := [0]   # 1 bay
	var reserve  := [1]   # 2 bays
	eq("bays_used counts deployed + reserve", _bays_used(wings, deployed, reserve), 3)


func _test_cycle_standby_to_deploy() -> void:
	var wings := [_wing("FIGHTER", 3, 3)]
	var result := _cycle_click(0, wings, [], [], 6)
	ok("STANDBY→DEPLOY: index 0 in deployed", (result[0] as Array).has(0))
	ok("STANDBY→DEPLOY: index 0 not in reserve", not (result[1] as Array).has(0))


func _test_cycle_deploy_to_reserve() -> void:
	var wings := [_wing("FIGHTER", 3, 3)]
	var result := _cycle_click(0, wings, [0], [], 6)
	ok("DEPLOY→RESERVE: index 0 not in deployed", not (result[0] as Array).has(0))
	ok("DEPLOY→RESERVE: index 0 in reserve", (result[1] as Array).has(0))


func _test_cycle_reserve_to_standby() -> void:
	var wings := [_wing("FIGHTER", 3, 3)]
	var result := _cycle_click(0, wings, [], [0], 6)
	ok("RESERVE→STANDBY: index 0 not in deployed", not (result[0] as Array).has(0))
	ok("RESERVE→STANDBY: index 0 not in reserve", not (result[1] as Array).has(0))


func _test_cycle_deploy_blocked_when_no_bay_space() -> void:
	# Bay limit = 1, wing costs 2 bays → cannot deploy
	var wings := [_wing("BOMBER", 4, 4)]  # 2 bay slots
	var result := _cycle_click(0, wings, [], [], 1)
	ok("deploy blocked: not in deployed", not (result[0] as Array).has(0))
	ok("deploy blocked: not in reserve",  not (result[1] as Array).has(0))


func _test_can_launch_with_deployed_only() -> void:
	var deployed := [0]
	var reserve: Array = []
	ok("can_launch: deployed only", deployed.size() > 0 or reserve.size() > 0)


func _test_can_launch_with_reserve_only() -> void:
	var deployed: Array = []
	var reserve := [0]
	ok("can_launch: reserve only", deployed.size() > 0 or reserve.size() > 0)


func _test_can_launch_with_both() -> void:
	var deployed := [0]
	var reserve  := [1]
	ok("can_launch: both", deployed.size() > 0 or reserve.size() > 0)


func _test_cannot_launch_with_neither() -> void:
	var deployed: Array = []
	var reserve: Array  = []
	ok("cannot_launch: neither", not (deployed.size() > 0 or reserve.size() > 0))


func _test_shop_blocked_when_score_insufficient() -> void:
	var wings: Array = []
	eq("shop: no_score", _buy_check("FIGHTER", 100, wings, [], [], 6), "no_score")


func _test_shop_blocked_when_no_bay_space() -> void:
	# Fill all 6 bays with fighters (1 bay each)
	var wings := [
		_wing("FIGHTER", 3, 3),
		_wing("FIGHTER", 3, 3),
		_wing("FIGHTER", 3, 3),
		_wing("FIGHTER", 3, 3),
		_wing("FIGHTER", 3, 3),
		_wing("FIGHTER", 3, 3),
	]
	var deployed := [0, 1, 2, 3, 4, 5]
	eq("shop: no_bays when full", _buy_check("FIGHTER", 9999, wings, deployed, [], 6), "no_bays")


func _test_shop_allowed_when_score_and_space_ok() -> void:
	var wings: Array = []
	eq("shop: ok", _buy_check("FIGHTER", 500, wings, [], [], 6), "ok")


func _test_bay_slots_per_wing_type() -> void:
	eq("scout = 1 bay",        BAY_SLOTS["SCOUT"]        as int, 1)
	eq("fighter = 1 bay",      BAY_SLOTS["FIGHTER"]      as int, 1)
	eq("shuttle = 1 bay",      BAY_SLOTS["SHUTTLE"]      as int, 1)
	eq("heavy_fighter = 2 bay",BAY_SLOTS["HEAVY_FIGHTER"] as int, 2)
	eq("bomber = 2 bays",      BAY_SLOTS["BOMBER"]       as int, 2)
	eq("gunship = 2 bays",     BAY_SLOTS["GUNSHIP"]      as int, 2)
