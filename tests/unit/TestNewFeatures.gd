extends "res://tests/TestBase.gd"

# =============================================================================
#  TestNewFeatures — carrier rearm economy, fog-of-war memory, fog-aware wing
#  orders, the RECON sweep, and the capital-wing roster rules.
#
#  Rewritten for RefactorPlan 0.2: this file used to carry a hand-copy of
#  `_consume_carrier_ammo_on_dock`, a second copy of `_update_visibility`
#  (which still auto-revealed the primary target), and retyped stat/price
#  tables. Every number here is now READ off the live script or data class, and
#  every behaviour assertion drives the real function on a mounted
#  TacticalView.
# =============================================================================

const TV = preload("res://scripts/ui/TacticalView.gd")
const TacticalScene = preload("res://scenes/TacticalView.tscn")
const Weapons = preload("res://scripts/data/Weapons.gd")
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")

const SEED: int = 0x5EED_1F0
const SECTORS: int = 18

const W_SPEED  := 0
const W_ACCEL  := 4
const W_TURN   := 5
const W_DETECT := 6


func _init() -> void:
	super("NewFeatures")


func run() -> void:
	GameManager.new_campaign(SECTORS, SEED)
	var v := _mount()

	# Carrier ammo depletion on rearm — real _consume_carrier_ammo_on_dock.
	_test_rearm_consumes_rockets_proportionally(v)
	_test_rearm_consumes_munitions_proportionally(v)
	_test_rearm_consumes_torps_proportionally(v)
	_test_rearm_always_charges_fuel(v)
	_test_rearm_no_charge_for_capital_ships(v)
	_test_rearm_full_loadout_max_charge(v)
	_test_rearm_empty_loadout_no_ordnance_charge(v)

	# Fog-of-war last-known — real _update_visibility.
	_test_last_known_updated_for_visible_enemy(v)
	_test_last_known_not_updated_for_invisible_enemy(v)
	_test_last_known_survives_loss_of_contact(v)
	_test_last_known_pruned_after_ghost_linger(v)

	# Fog-aware wing orders — real _nearest_visible_enemy / _move_wing.
	_test_intercept_targets_visible_only(v)
	_test_strike_uses_last_known_when_invisible(v)
	_test_strike_closes_on_a_visible_target(v)

	# RECON sweep.
	_test_recon_order_value()
	_test_scout_safe_dist()
	_test_recon_detect_range()
	_test_recon_retreats_when_enemy_close(v)
	_test_recon_holds_course_when_enemy_is_far(v)

	# Capital / new wing types.
	_test_new_wing_bay_slots()
	_test_new_wing_ordnance_never_dry(v)
	_test_cruiser_min_class()
	_test_shop_costs()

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


# A bare TUnit. Real class, production defaults — only what a test needs is set.
func _unit(id: int, team: int, pos: Vector2, utype: String = "frigate"):
	var u = TV.TUnit.new()
	u.id = id
	u.team = team
	u.position = pos
	u.unit_type = utype
	return u


func _wing_unit(id: int, type_key: String, pos: Vector2):
	var u = _unit(id, 0, pos, type_key)
	u.is_wing = true
	u.ai_controlled = false
	u.craft_idx = 0
	var s: Array = TV.WING_STATS[type_key]
	u.speed = float(s[W_SPEED])
	u.accel = float(s[W_ACCEL])
	u.turn_rate = float(s[W_TURN])
	u.detect_range = float(s[W_DETECT])
	return u


# Install a controlled unit set and neutralise the other fog inputs.
func _install(v: Node, units: Array) -> void:
	v._units.clear()
	v._wing_index.clear()
	for u in units:
		v._units[u.id] = u
	v._hazards = []
	v._pings = []
	v._cloak_revealers = 0
	v._primary_id = -1
	v._last_known_by_team = {0: {}, 1: {}}
	v._mission_time = 0.0


func _fog(v: Node, units: Array) -> void:
	_install(v, units)
	v._update_visibility()


# ---------------------------------------------------------------------------
# Rearm depletion — real _consume_carrier_ammo_on_dock()
# ---------------------------------------------------------------------------

func _wing(type_key: String, missiles: int, max_m: int, ammo: int, max_a: int,
		torps: int, max_t: int):
	var u = TV.TUnit.new()
	u.unit_type = type_key
	u.is_wing = true
	u.owner_peer_id = GameManager.local_peer_id
	u.missiles = missiles;  u.max_missiles = max_m
	u.ammo = ammo;          u.max_ammo = max_a
	u.torpedoes = torps;    u.max_torpedoes = max_t
	return u


# Run the real dock-consumption path with full carrier stores and return what
# it drew down: [fuel, rockets, torpedoes, munitions].
func _rearm_cost(v: Node, wing) -> Array:
	GameManager.fuel = 1.0
	GameManager.rockets = 1.0
	GameManager.torpedoes = 1.0
	GameManager.munitions = 1.0
	v._consume_carrier_ammo_on_dock(wing)
	return [
		1.0 - GameManager.fuel,
		1.0 - GameManager.rockets,
		1.0 - GameManager.torpedoes,
		1.0 - GameManager.munitions,
	]


func _test_rearm_consumes_rockets_proportionally(v: Node) -> void:
	var cost := _rearm_cost(v, _wing("FIGHTER", 0, 8, 10, 20, 0, 0))
	approx("full missile spend draws RELOAD_ROCKETS",
		cost[1] as float, Weapons.RELOAD_ROCKETS)
	var cost2 := _rearm_cost(v, _wing("FIGHTER", 4, 8, 10, 20, 0, 0))
	approx("half missile spend draws half",
		cost2[1] as float, Weapons.RELOAD_ROCKETS * 0.5)


func _test_rearm_consumes_munitions_proportionally(v: Node) -> void:
	var cost := _rearm_cost(v, _wing("GUNSHIP", 0, 0, 0, 48, 0, 0))
	approx("full ammo spend draws RELOAD_MUNITIONS",
		cost[3] as float, Weapons.RELOAD_MUNITIONS)
	var cost2 := _rearm_cost(v, _wing("GUNSHIP", 0, 0, 24, 48, 0, 0))
	approx("half ammo spend draws half",
		cost2[3] as float, Weapons.RELOAD_MUNITIONS * 0.5)


func _test_rearm_consumes_torps_proportionally(v: Node) -> void:
	var cost := _rearm_cost(v, _wing("BOMBER", 0, 0, 0, 16, 0, 6))
	approx("full torp spend draws RELOAD_TORPS",
		cost[2] as float, Weapons.RELOAD_TORPS)
	var cost2 := _rearm_cost(v, _wing("BOMBER", 0, 0, 0, 16, 3, 6))
	approx("half torp spend draws half",
		cost2[2] as float, Weapons.RELOAD_TORPS * 0.5)


func _test_rearm_always_charges_fuel(v: Node) -> void:
	# A wing that spent nothing still burns the sortie's fuel.
	var cost := _rearm_cost(v, _wing("FIGHTER", 8, 8, 20, 20, 0, 0))
	approx("fuel charged with full ordnance",
		cost[0] as float, Weapons.FUEL_COST_RTB)


func _test_rearm_no_charge_for_capital_ships(v: Node) -> void:
	# A hull with no magazines at all returns before any charge — fuel included.
	var cost := _rearm_cost(v, _wing("FRIGATE", 0, 0, 0, 0, 0, 0))
	approx("frigate: no rockets charge",   cost[1] as float, 0.0)
	approx("frigate: no torps charge",     cost[2] as float, 0.0)
	approx("frigate: no munitions charge", cost[3] as float, 0.0)
	approx("frigate: no fuel charge",      cost[0] as float, 0.0)


func _test_rearm_full_loadout_max_charge(v: Node) -> void:
	var cost := _rearm_cost(v, _wing("HEAVY_FIGHTER", 0, 10, 0, 24, 0, 0))
	approx("max rockets",   cost[1] as float, Weapons.RELOAD_ROCKETS)
	approx("max munitions", cost[3] as float, Weapons.RELOAD_MUNITIONS)
	approx("fuel charged",  cost[0] as float, Weapons.FUEL_COST_RTB)


func _test_rearm_empty_loadout_no_ordnance_charge(v: Node) -> void:
	var cost := _rearm_cost(v, _wing("RECON", 6, 6, 14, 14, 0, 0))
	approx("full recon: no rockets cost",   cost[1] as float, 0.0)
	approx("full recon: no munitions cost", cost[3] as float, 0.0)
	approx("full recon: fuel charged",      cost[0] as float, Weapons.FUEL_COST_RTB)


# ---------------------------------------------------------------------------
# Fog-of-war last-known — real _update_visibility()
# ---------------------------------------------------------------------------

func _test_last_known_updated_for_visible_enemy(v: Node) -> void:
	var scout = _wing_unit(1, "SCOUT", Vector2.ZERO)
	_fog(v, [scout, _unit(2, 1, Vector2(200.0, 0.0))])
	var mem: Dictionary = v._last_known_for(0)
	ok("a visible enemy is remembered", mem.has(2))
	if mem.has(2):
		approx("…at the position it was seen",
			float((mem[2]["pos"] as Vector2).x), 200.0)
		eq("…with its hull type", String(mem[2]["type"]), "frigate")
		ok("…and its faction, for the ghost blip", mem[2].has("faction"))


func _test_last_known_not_updated_for_invisible_enemy(v: Node) -> void:
	var scout = _wing_unit(1, "SCOUT", Vector2.ZERO)
	var far: float = scout.detect_range + 200.0
	_fog(v, [scout, _unit(2, 1, Vector2(far, 0.0))])
	ok("an enemy never seen is not remembered", not v._last_known_for(0).has(2))


# Losing contact must NOT drop the memory — that memory is what STRIKE flies to
# and what draws the grey '?' ghost.
func _test_last_known_survives_loss_of_contact(v: Node) -> void:
	var scout = _wing_unit(1, "SCOUT", Vector2.ZERO)
	var foe = _unit(2, 1, Vector2(200.0, 0.0))
	_fog(v, [scout, foe])
	ok("contact made", v._vis_set_for(0).has(2))

	foe.position = Vector2(scout.detect_range + 400.0, 0.0)
	v._update_visibility()
	ok("contact lost", not v._vis_set_for(0).has(2))
	ok("…but the last-known entry stays", v._last_known_for(0).has(2))
	approx("…frozen at the last place it was seen",
		float((v._last_known_for(0)[2]["pos"] as Vector2).x), 200.0)


# A dead enemy is NOT pruned on the tick it dies — the ghost lingers for
# GHOST_LINGER seconds so the kill registers visually first.
func _test_last_known_pruned_after_ghost_linger(v: Node) -> void:
	var scout = _wing_unit(1, "SCOUT", Vector2.ZERO)
	var foe = _unit(2, 1, Vector2(200.0, 0.0))
	_fog(v, [scout, foe])
	ok("contact remembered before the kill", v._last_known_for(0).has(2))

	foe.hull = 0.0
	v._update_visibility()
	ok("a fresh kill still shows a ghost", v._last_known_for(0).has(2))

	v._mission_time = TV.GHOST_LINGER + 0.001
	v._update_visibility()
	ok("the ghost is dropped once GHOST_LINGER expires",
		not v._last_known_for(0).has(2))


# ---------------------------------------------------------------------------
# Fog-aware orders
# ---------------------------------------------------------------------------

# The intercept picker walks the side's visible-opponent array, so a nearer but
# unseen contact must lose to a farther visible one.
func _test_intercept_targets_visible_only(v: Node) -> void:
	var scout = _wing_unit(1, "SCOUT", Vector2.ZERO)
	var hidden = _unit(2, 1, Vector2(50.0, 0.0))
	hidden.cloak_until = 100.0
	hidden.cloak_decloak_until = 0.0
	var seen = _unit(3, 1, Vector2(200.0, 0.0))
	_fog(v, [scout, hidden, seen])
	ok("the cloaked contact is not visible", not v._vis_set_for(0).has(2))
	var pick = v._nearest_visible_enemy(Vector2.ZERO, [], 0)
	ok("the picker returned a target", pick != null)
	if pick != null:
		eq("intercept takes the visible contact, not the closer hidden one",
			pick.id, 3)


# STRIKE on a target lost to fog flies to the remembered position, not to where
# the target actually is.
func _test_strike_uses_last_known_when_invisible(v: Node) -> void:
	var start := Vector2(8000.0, 6000.0)
	var seen_at := start + Vector2(600.0, 0.0)
	var bomber = _wing_unit(1, "BOMBER", start)
	bomber.detect_range = 1000.0
	bomber.facing = 0.0
	var foe = _unit(2, 1, seen_at, "FIGHTER")
	_fog(v, [bomber, foe])
	ok("the target was seen once", v._last_known_for(0).has(2))

	# It cloaks and runs — the memory stays at seen_at.
	foe.cloak_until = 100.0
	foe.cloak_decloak_until = 0.0
	foe.position = start + Vector2(0.0, -4000.0)
	v._update_visibility()
	ok("the target is now hidden", not v._vis_set_for(0).has(2))

	bomber.order = TV.WingOrder.STRIKE
	bomber.strike_target_id = 2
	var d0: float = bomber.position.distance_to(seen_at)
	for _i in 20:
		v._move_wing(bomber, TV.SIM_DT)
	ok("the striker closes on the remembered position",
		bomber.position.distance_to(seen_at) < d0)
	ok("…heading that way, not toward the target's real position",
		bomber.position.x > start.x)
	ok("…so it gets no further from where the target actually went",
		bomber.position.distance_to(foe.position) >= 4000.0)


func _test_strike_closes_on_a_visible_target(v: Node) -> void:
	var start := Vector2(8000.0, 6000.0)
	var bomber = _wing_unit(1, "BOMBER", start)
	bomber.detect_range = 1000.0
	bomber.facing = 0.0
	var foe = _unit(2, 1, start + Vector2(600.0, 0.0), "FIGHTER")
	_fog(v, [bomber, foe])
	ok("the target is visible", v._vis_set_for(0).has(2))
	approx("a visible target's memory tracks its live position",
		float((v._last_known_for(0)[2]["pos"] as Vector2).x), foe.position.x)

	bomber.order = TV.WingOrder.STRIKE
	bomber.strike_target_id = 2
	var d0: float = bomber.position.distance_to(foe.position)
	for _i in 20:
		v._move_wing(bomber, TV.SIM_DT)
	ok("the striker closes on a visible target",
		bomber.position.distance_to(foe.position) < d0)


# ---------------------------------------------------------------------------
# RECON sweep
# ---------------------------------------------------------------------------

func _test_recon_order_value() -> void:
	# The order slot formerly called SCOUT. The enum is the canonical source;
	# the value matters because it is serialized into CommandData.
	eq("RECON is order slot 5", int(TV.WingOrder.RECON), 5)
	eq("…and WAYPOINT follows it", int(TV.WingOrder.WAYPOINT), 6)


func _test_scout_safe_dist() -> void:
	approx("SCOUT_SAFE_DIST", TV.SCOUT_SAFE_DIST, 700.0)
	# Raised from 520 (owner decision, 2026-12-12): enemy detect range is aggro
	# range, so a scout holding the old "safe" distance from a frigate sat
	# inside the 620 px picket. The full bracket — above every enemy sensor,
	# below the retreating airframe's own — is derived from the live tables in
	# TestFogOfWar._test_scout_standoff_clears_every_sensor; these two are the
	# headline relationships kept here next to the RECON behaviour tests.
	var frigate: float = float(TV.ENEMY_STATS["frigate"][4])
	var destroyer: float = float(TV.ENEMY_STATS["destroyer"][4])
	ok("safe dist clears the destroyer/cruiser envelope",
		TV.SCOUT_SAFE_DIST > destroyer)
	ok("safe dist clears the frigate picket, the longest enemy sensor",
		TV.SCOUT_SAFE_DIST > frigate)


func _test_recon_detect_range() -> void:
	var recon: float = float(TV.WING_STATS["RECON"][W_DETECT])
	approx("RECON detect range", recon, 800.0)
	ok("RECON out-ranges its own safe distance", recon > TV.SCOUT_SAFE_DIST)
	ok("RECON out-ranges the enemy frigate picket",
		recon > float(TV.ENEMY_STATS["frigate"][4]))
	ok("the Scout still out-senses the Recon",
		float(TV.WING_STATS["SCOUT"][W_DETECT]) > recon)


# Drives the real RECON sweep in _move_wing. Geometry is picked so the sweep
# leg and the retreat leg are perpendicular: the orbit pulls +y, the retreat
# pushes +x. Only the retreat can move the craft along +x.
func _recon_sweep_drift_x(v: Node, enemy_offset: float) -> float:
	var at := Vector2(8000.0, 6000.0)
	var recon = _wing_unit(1, "RECON", at)
	recon.order = TV.WingOrder.RECON
	recon.patrol_center = at
	recon.patrol_angle = PI / 2.0     # sweep destination lies at +y
	recon.facing = PI / 2.0
	var foe = _unit(2, 1, at + Vector2(enemy_offset, 0.0))
	_fog(v, [recon, foe])
	ok("the sweeping craft can see the contact at %.0f px" % absf(enemy_offset),
		v._vis_set_for(0).has(2))
	for _i in 10:
		v._move_wing(recon, TV.SIM_DT)
	return recon.position.x - at.x


func _test_recon_retreats_when_enemy_close(v: Node) -> void:
	# Enemy 200 px to the -x side: inside SCOUT_SAFE_DIST → push away (+x).
	var dx := _recon_sweep_drift_x(v, -200.0)
	ok("a RECON wing backs away from a contact inside SCOUT_SAFE_DIST", dx > 1.0)


func _test_recon_holds_course_when_enemy_is_far(v: Node) -> void:
	# Derived, not retyped: the contact must sit OUTSIDE SCOUT_SAFE_DIST but
	# still INSIDE the Recon's own sensors, or the test proves nothing — if it
	# were invisible the wing would hold course for the wrong reason. A literal
	# 600 px was "outside" at the old 520 standoff and is inside the new 700.
	var detect: float = float(TV.WING_STATS["RECON"][6])
	var far: float = TV.SCOUT_SAFE_DIST + 50.0
	ok("the far contact is still inside the Recon's sensors (%.0f < %.0f)"
		% [far, detect], far < detect)
	var dx := _recon_sweep_drift_x(v, -far)
	ok("a contact outside SCOUT_SAFE_DIST does not push the sweep off course",
		dx <= 1.0)


# ---------------------------------------------------------------------------
# Capital / new wing types
# ---------------------------------------------------------------------------

func _test_new_wing_bay_slots() -> void:
	eq("RECON = 1 bay", int(WingData.BAY_SLOTS[WingData.WingType.RECON]), 1)
	# Capitals do not occupy hangar bays — they fly alongside the carrier.
	eq("FRIGATE consumes 0 bays",   int(WingData.BAY_SLOTS[WingData.WingType.FRIGATE]), 0)
	eq("DESTROYER consumes 0 bays", int(WingData.BAY_SLOTS[WingData.WingType.DESTROYER]), 0)
	eq("CRUISER consumes 0 bays",   int(WingData.BAY_SLOTS[WingData.WingType.CRUISER]), 0)
	# Escort-slot costs scale with capital size.
	eq("FRIGATE = 1 escort slot",
		int(WingData.ESCORT_SLOTS[WingData.WingType.FRIGATE]), 1)
	eq("DESTROYER = 2 escort slots",
		int(WingData.ESCORT_SLOTS[WingData.WingType.DESTROYER]), 2)
	eq("CRUISER = 3 escort slots",
		int(WingData.ESCORT_SLOTS[WingData.WingType.CRUISER]), 3)
	# No small craft may claim an escort slot, and no capital a bay.
	for wt in WingData.ESCORT_SLOTS.keys():
		eq("a capital type claims no bay", int(WingData.BAY_SLOTS[wt]), 0)
	# Carrier classes scale escort capacity.
	eq("Escort carrier = 2 escort slots",
		int(GameManager.CARRIER_STATS[GameManager.CarrierClass.ESCORT]["escorts"]), 2)
	eq("Fleet carrier = 4 escort slots",
		int(GameManager.CARRIER_STATS[GameManager.CarrierClass.FLEET]["escorts"]), 4)
	eq("Super carrier = 6 escort slots",
		int(GameManager.CARRIER_STATS[GameManager.CarrierClass.SUPER]["escorts"]), 6)


func _test_new_wing_ordnance_never_dry(v: Node) -> void:
	# Capital wings carry no magazines, so WINCHESTER auto-RTB can never fire
	# on them. Asserted through the real _wing_is_dry over real hardpoints.
	for t: String in ["FRIGATE", "DESTROYER", "CRUISER"]:
		var ord: Array = Weapons.WING_ORDNANCE[t]
		ok("%s carries no magazines" % t,
			int(ord[0]) == 0 and int(ord[1]) == 0 and int(ord[2]) == 0)
		var u = _wing_unit(90, t, Vector2.ZERO)
		v._populate_weapons(u)
		ok("%s has hardpoints" % t, not u.weapons.is_empty())
		ok("%s is never dry" % t, not v._wing_is_dry(u))
	# The contrast case: a small craft out of everything IS dry.
	var dry = _wing_unit(91, "FIGHTER", Vector2.ZERO)
	v._populate_weapons(dry)
	dry.missiles = 0; dry.ammo = 0; dry.torpedoes = 0
	ok("an empty fighter is dry", v._wing_is_dry(dry))


func _test_cruiser_min_class() -> void:
	eq("CRUISER requires min class 1 (Fleet)",
		int(CampaignCmds.WING_MIN_CLASS.get(WingData.WingType.CRUISER, 0)), 1)
	eq("FRIGATE requires no min class",
		int(CampaignCmds.WING_MIN_CLASS.get(WingData.WingType.FRIGATE, 0)), 0)
	eq("RECON requires no min class",
		int(CampaignCmds.WING_MIN_CLASS.get(WingData.WingType.RECON, 0)), 0)


func _test_shop_costs() -> void:
	var costs: Dictionary = CampaignCmds.WING_COSTS
	eq("RECON cost",     int(costs[WingData.WingType.RECON]), 300)
	eq("FRIGATE cost",   int(costs[WingData.WingType.FRIGATE]), 700)
	eq("DESTROYER cost", int(costs[WingData.WingType.DESTROYER]), 1100)
	eq("CRUISER cost",   int(costs[WingData.WingType.CRUISER]), 2000)
	ok("capital ships cost more than the fighter they escort",
		int(costs[WingData.WingType.FRIGATE]) > int(costs[WingData.WingType.FIGHTER]))
	# Capital prices are strictly ordered by escort-slot cost.
	ok("DESTROYER outprices FRIGATE",
		int(costs[WingData.WingType.DESTROYER]) > int(costs[WingData.WingType.FRIGATE]))
	ok("CRUISER outprices DESTROYER",
		int(costs[WingData.WingType.CRUISER]) > int(costs[WingData.WingType.DESTROYER]))
