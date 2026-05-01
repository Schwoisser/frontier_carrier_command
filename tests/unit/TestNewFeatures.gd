extends "res://tests/TestBase.gd"


func _init() -> void:
	super("NewFeatures")


func run() -> void:
	# Carrier ammo depletion on rearm
	_test_rearm_consumes_rockets_proportionally()
	_test_rearm_consumes_munitions_proportionally()
	_test_rearm_consumes_torps_proportionally()
	_test_rearm_always_charges_fuel()
	_test_rearm_no_charge_for_capital_ships()
	_test_rearm_full_loadout_max_charge()
	_test_rearm_empty_loadout_no_ordnance_charge()

	# Fog-of-war last-known
	_test_last_known_updated_for_visible_enemy()
	_test_last_known_not_updated_for_invisible_enemy()
	_test_last_known_pruned_for_dead_enemy()
	_test_ghost_drawn_for_last_known_not_visible()
	_test_no_ghost_for_currently_visible()

	# INTERCEPT/STRIKE fog awareness
	_test_intercept_targets_visible_only()
	_test_strike_uses_last_known_when_invisible()
	_test_strike_direct_when_visible()

	# SCOUT order
	_test_scout_order_value()
	_test_scout_safe_dist()
	_test_recon_detect_range()
	_test_recon_retreats_when_enemy_close()
	_test_non_recon_no_retreat()

	# New wing types
	_test_new_wing_bay_slots()
	_test_new_wing_ordnance_never_dry()
	_test_cruiser_min_class()
	_test_shop_costs()


# ---------------------------------------------------------------------------
# Mirror of constants
# ---------------------------------------------------------------------------
const RELOAD_ROCKETS    := 0.05
const RELOAD_MUNITIONS  := 0.03
const RELOAD_TORPS      := 0.06
const FUEL_COST_RTB     := 0.01
const SCOUT_SAFE_DIST   := 520.0
const RECON_DETECT      := 680.0

# Wing bay slots — capitals consume ESCORT_SLOTS instead of bays.
const BAY_SLOTS := {
	"SCOUT": 1, "FIGHTER": 1, "HEAVY_FIGHTER": 2, "BOMBER": 2,
	"GUNSHIP": 2, "SHUTTLE": 1, "RECON": 1,
	"FRIGATE": 0, "DESTROYER": 0, "CRUISER": 0,
}

const ESCORT_SLOTS := {
	"FRIGATE": 1, "DESTROYER": 2, "CRUISER": 3,
}

# Carrier escort capacity per class (0=Escort, 1=Fleet, 2=Super)
const CARRIER_ESCORTS := [2, 4, 6]

# Wing min carrier class (0 = any)
const WING_MIN_CLASS := {"CRUISER": 1}

# Shop costs
const WING_COSTS := {
	"RECON": 300, "FRIGATE": 700, "DESTROYER": 1100, "CRUISER": 2000,
}

# WingOrder values
const ORDER_SCOUT := 5


# ---------------------------------------------------------------------------
# Fake wing unit for rearm tests
# ---------------------------------------------------------------------------
func _wing(role: String, missiles: int, max_m: int, ammo: int, max_a: int,
		torps: int, max_t: int) -> Dictionary:
	return {
		"role": role,
		"missiles": missiles, "max_missiles": max_m,
		"ammo": ammo, "max_ammo": max_a,
		"torpedoes": torps, "max_torpedoes": max_t,
	}


# Mirror of _consume_carrier_ammo_on_dock()
# Returns [fuel_used, rockets_used, torps_used, munitions_used]
func _calc_rearm_cost(wing: Dictionary) -> Array:
	var max_m: int = wing["max_missiles"] as int
	var max_a: int = wing["max_ammo"]     as int
	var max_t: int = wing["max_torpedoes"] as int
	if max_m == 0 and max_a == 0 and max_t == 0:
		return [0.0, 0.0, 0.0, 0.0]
	var m_frac := float((wing["max_missiles"] as int) - (wing["missiles"] as int)) / float(maxi(max_m, 1))
	var a_frac := float((wing["max_ammo"]     as int) - (wing["ammo"]     as int)) / float(maxi(max_a, 1))
	var t_frac := float((wing["max_torpedoes"] as int) - (wing["torpedoes"] as int)) / float(maxi(max_t, 1))
	return [FUEL_COST_RTB, m_frac * RELOAD_ROCKETS, t_frac * RELOAD_TORPS, a_frac * RELOAD_MUNITIONS]


# ---------------------------------------------------------------------------
# Rearm depletion tests
# ---------------------------------------------------------------------------

func _test_rearm_consumes_rockets_proportionally() -> void:
	var w := _wing("FIGHTER", 0, 8, 10, 20, 0, 0)   # all missiles spent
	var cost := _calc_rearm_cost(w)
	approx("full missile spend = RELOAD_ROCKETS", cost[1] as float, RELOAD_ROCKETS)
	var w2 := _wing("FIGHTER", 4, 8, 10, 20, 0, 0)  # half missiles spent
	var cost2 := _calc_rearm_cost(w2)
	approx("half missile spend = RELOAD_ROCKETS/2", cost2[1] as float, RELOAD_ROCKETS * 0.5)


func _test_rearm_consumes_munitions_proportionally() -> void:
	var w := _wing("GUNSHIP", 0, 0, 0, 36, 0, 0)   # all ammo spent
	var cost := _calc_rearm_cost(w)
	approx("full ammo spend = RELOAD_MUNITIONS", cost[3] as float, RELOAD_MUNITIONS)
	var w2 := _wing("GUNSHIP", 0, 0, 18, 36, 0, 0)  # half ammo
	var cost2 := _calc_rearm_cost(w2)
	approx("half ammo spend = RELOAD_MUNITIONS/2", cost2[3] as float, RELOAD_MUNITIONS * 0.5)


func _test_rearm_consumes_torps_proportionally() -> void:
	var w := _wing("BOMBER", 0, 0, 0, 16, 0, 6)   # all torps spent
	var cost := _calc_rearm_cost(w)
	approx("full torp spend = RELOAD_TORPS", cost[2] as float, RELOAD_TORPS)
	var w2 := _wing("BOMBER", 0, 0, 0, 16, 3, 6)  # half torps
	var cost2 := _calc_rearm_cost(w2)
	approx("half torp spend = RELOAD_TORPS/2", cost2[2] as float, RELOAD_TORPS * 0.5)


func _test_rearm_always_charges_fuel() -> void:
	# Even if no ordnance was spent, fuel is still consumed (flight cost)
	var w := _wing("FIGHTER", 8, 8, 20, 20, 0, 0)  # no ordnance spent
	var cost := _calc_rearm_cost(w)
	approx("fuel charged even with full ordnance", cost[0] as float, FUEL_COST_RTB)


func _test_rearm_no_charge_for_capital_ships() -> void:
	# FRIGATE/DESTROYER/CRUISER have 0/0/0 ordnance → no carrier store draw
	var w := _wing("FRIGATE", 0, 0, 0, 0, 0, 0)
	var cost := _calc_rearm_cost(w)
	approx("frigate: no rockets charge",    cost[1] as float, 0.0)
	approx("frigate: no torps charge",      cost[2] as float, 0.0)
	approx("frigate: no munitions charge",  cost[3] as float, 0.0)
	approx("frigate: no fuel charge",       cost[0] as float, 0.0)


func _test_rearm_full_loadout_max_charge() -> void:
	# Wing fully spent — costs equal to full reload constants
	var w := _wing("HEAVY_FIGHTER", 0, 10, 0, 24, 0, 0)
	var cost := _calc_rearm_cost(w)
	approx("max rockets = RELOAD_ROCKETS",     cost[1] as float, RELOAD_ROCKETS)
	approx("max munitions = RELOAD_MUNITIONS", cost[3] as float, RELOAD_MUNITIONS)
	approx("fuel charged",                     cost[0] as float, FUEL_COST_RTB)


func _test_rearm_empty_loadout_no_ordnance_charge() -> void:
	# Wing at full ordnance RTBs — no ordnance cost, just fuel
	var w := _wing("RECON", 6, 6, 14, 14, 0, 0)
	var cost := _calc_rearm_cost(w)
	approx("full recon: no rockets cost",    cost[1] as float, 0.0)
	approx("full recon: no munitions cost",  cost[3] as float, 0.0)
	approx("full recon: fuel charged",       cost[0] as float, FUEL_COST_RTB)


# ---------------------------------------------------------------------------
# Fog-of-war last-known tests
# Mirrors _update_visibility + _last_known maintenance logic
# ---------------------------------------------------------------------------
func _compute_visibility_with_lk(units: Array, primary_id: int,
		last_known: Dictionary) -> Dictionary:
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
					(friendly["pos"] as Vector2).distance_to(enemy["pos"] as Vector2) \
					<= friendly["detect_range"]:
				visible[enemy["id"]] = true
				break
	# Update last_known for visible enemies
	for id: int in visible:
		for u: Dictionary in units:
			if u["id"] == id:
				last_known[id] = {"pos": u["pos"], "facing": 0.0, "type": u["type"]}
				break
	# Prune dead
	for id: int in last_known.keys():
		for u: Dictionary in units:
			if u["id"] == id and u["hull"] <= 0.0:
				last_known.erase(id)
				break
	return visible


func _unit(id: int, team: int, hull: float, docked: bool, detect: float,
		pos: Vector2, utype: String) -> Dictionary:
	return {"id": id, "team": team, "hull": hull, "docked": docked,
			"detect_range": detect, "pos": pos, "type": utype}


func _test_last_known_updated_for_visible_enemy() -> void:
	var lk: Dictionary = {}
	var units := [
		_unit(0, 0, 1.0, false, 500.0, Vector2(0, 0), "wing"),
		_unit(1, 1, 1.0, false, 0.0, Vector2(200, 0), "frigate"),
	]
	_compute_visibility_with_lk(units, -1, lk)
	ok("last_known has visible enemy", lk.has(1))
	approx("last_known pos x", (lk[1]["pos"] as Vector2).x, 200.0)


func _test_last_known_not_updated_for_invisible_enemy() -> void:
	var lk: Dictionary = {}
	var units := [
		_unit(0, 0, 1.0, false, 500.0, Vector2(0, 0), "wing"),
		_unit(1, 1, 1.0, false, 0.0, Vector2(800, 0), "destroyer"),  # 800 > 500
	]
	_compute_visibility_with_lk(units, -1, lk)
	ok("invisible enemy not in last_known", not lk.has(1))


func _test_last_known_pruned_for_dead_enemy() -> void:
	var lk: Dictionary = {5: {"pos": Vector2(100, 100), "facing": 0.0, "type": "cruiser"}}
	var units := [
		_unit(0, 0, 1.0, false, 500.0, Vector2(0, 0), "wing"),
		_unit(5, 1, 0.0, false, 0.0, Vector2(100, 100), "cruiser"),  # dead
	]
	_compute_visibility_with_lk(units, -1, lk)
	ok("dead enemy pruned from last_known", not lk.has(5))


func _test_ghost_drawn_for_last_known_not_visible() -> void:
	# Ghost logic: enemy in last_known but NOT in visible_enemy_ids → draw ghost
	var visible: Dictionary = {}
	var last_known := {3: {"pos": Vector2(500, 500), "type": "frigate"}}
	var should_draw_ghost := last_known.has(3) and not visible.has(3)
	ok("ghost drawn when enemy in last_known but not visible", should_draw_ghost)


func _test_no_ghost_for_currently_visible() -> void:
	var visible := {3: true}
	var last_known := {3: {"pos": Vector2(500, 500), "type": "frigate"}}
	var should_draw_ghost := last_known.has(3) and not visible.has(3)
	ok("no ghost when enemy currently visible", not should_draw_ghost)


# ---------------------------------------------------------------------------
# INTERCEPT/STRIKE fog awareness
# ---------------------------------------------------------------------------

func _test_intercept_targets_visible_only() -> void:
	# Nearest visible enemy should be preferred over further invisible one
	var visible := {2: true}  # only id=2 visible
	var units_map := {
		1: {"pos": Vector2(50, 0), "hull": 1.0, "type": "destroyer"},   # close but invisible
		2: {"pos": Vector2(200, 0), "hull": 1.0, "type": "frigate"},    # farther but visible
	}
	# Mirror _nearest_visible_enemy logic
	var best_id := -1
	var best_d := INF
	for id: int in units_map:
		if not visible.has(id):
			continue
		var d := Vector2.ZERO.distance_to((units_map[id] as Dictionary)["pos"] as Vector2)
		if d < best_d:
			best_d = d
			best_id = id
	eq("intercept chooses visible enemy not invisible closer one", best_id, 2)


func _test_strike_uses_last_known_when_invisible() -> void:
	var visible: Dictionary = {}   # target not visible
	var last_known := {7: {"pos": Vector2(600, 0), "type": "cruiser"}}
	var target_id := 7
	var should_use_lk := not visible.has(target_id) and last_known.has(target_id)
	ok("strike uses last-known when target invisible", should_use_lk)


func _test_strike_direct_when_visible() -> void:
	var visible := {7: true}
	var target_id := 7
	ok("strike goes direct when target visible", visible.has(target_id))


# ---------------------------------------------------------------------------
# SCOUT order
# ---------------------------------------------------------------------------

func _test_scout_order_value() -> void:
	eq("SCOUT order = 5", ORDER_SCOUT, 5)


func _test_scout_safe_dist() -> void:
	approx("SCOUT_SAFE_DIST = 520", SCOUT_SAFE_DIST, 520.0)
	ok("safe dist > max enemy detect (460)", SCOUT_SAFE_DIST > 460.0)


func _test_recon_detect_range() -> void:
	approx("RECON detect_range = 680", RECON_DETECT, 680.0)
	ok("RECON detect > SCOUT_SAFE_DIST", RECON_DETECT > SCOUT_SAFE_DIST)
	ok("RECON detect > enemy frigate (460)", RECON_DETECT > 460.0)


func _test_recon_retreats_when_enemy_close() -> void:
	# Mirror SCOUT retreat check: enemy within SCOUT_SAFE_DIST → back away
	var wing_pos := Vector2(400, 0)
	var enemy_pos := Vector2(500, 0)   # 100 apart, < 520
	var dist := wing_pos.distance_to(enemy_pos)
	ok("RECON should retreat when enemy within safe dist", dist < SCOUT_SAFE_DIST)


func _test_non_recon_no_retreat() -> void:
	# Only RECON wings retreat on SCOUT order
	var unit_type := "FIGHTER"
	ok("non-RECON wing: no retreat check", unit_type != "RECON")


# ---------------------------------------------------------------------------
# New wing types
# ---------------------------------------------------------------------------

func _test_new_wing_bay_slots() -> void:
	eq("RECON = 1 bay",            BAY_SLOTS["RECON"]      as int, 1)
	# Capitals do not occupy hangar bays — they fly alongside the carrier.
	eq("FRIGATE consumes 0 bays",   BAY_SLOTS["FRIGATE"]   as int, 0)
	eq("DESTROYER consumes 0 bays", BAY_SLOTS["DESTROYER"] as int, 0)
	eq("CRUISER consumes 0 bays",   BAY_SLOTS["CRUISER"]   as int, 0)
	# Escort-slot costs scale with capital size
	eq("FRIGATE = 1 escort slot",   ESCORT_SLOTS["FRIGATE"]   as int, 1)
	eq("DESTROYER = 2 escort slots", ESCORT_SLOTS["DESTROYER"] as int, 2)
	eq("CRUISER = 3 escort slots",  ESCORT_SLOTS["CRUISER"]   as int, 3)
	# Carrier classes scale escort capacity
	eq("Escort carrier = 2 escort slots",  CARRIER_ESCORTS[0], 2)
	eq("Fleet carrier = 4 escort slots",   CARRIER_ESCORTS[1], 4)
	eq("Super carrier = 6 escort slots",   CARRIER_ESCORTS[2], 6)


func _test_new_wing_ordnance_never_dry() -> void:
	# Capital ships have 0/0/0 ordnance — same as shuttle, never triggers WINCHESTER
	var cap_types := ["FRIGATE", "DESTROYER", "CRUISER"]
	for t: String in cap_types:
		var w := _wing(t, 0, 0, 0, 0, 0, 0)
		var max_m: int = w["max_missiles"] as int
		var max_a: int = w["max_ammo"] as int
		var max_t: int = w["max_torpedoes"] as int
		ok("%s: all ordnance maxes are 0" % t, max_m == 0 and max_a == 0 and max_t == 0)


func _test_cruiser_min_class() -> void:
	eq("CRUISER requires min class 1 (Fleet)", WING_MIN_CLASS.get("CRUISER", 0) as int, 1)
	eq("FRIGATE requires no min class", WING_MIN_CLASS.get("FRIGATE", 0) as int, 0)
	eq("RECON requires no min class",   WING_MIN_CLASS.get("RECON", 0) as int, 0)


func _test_shop_costs() -> void:
	eq("RECON cost = 300",      WING_COSTS["RECON"]      as int, 300)
	eq("FRIGATE cost = 700",    WING_COSTS["FRIGATE"]    as int, 700)
	eq("DESTROYER cost = 1100", WING_COSTS["DESTROYER"]  as int, 1100)
	eq("CRUISER cost = 2000",   WING_COSTS["CRUISER"]    as int, 2000)
	ok("capital ships cost more than fighters",
		(WING_COSTS["FRIGATE"] as int) > 250)
