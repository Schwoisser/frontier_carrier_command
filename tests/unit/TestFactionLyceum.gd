extends "res://tests/TestBase.gd"

# Lyceum faction package (specs/factions.md §1.3, work package F2).
#
#   1. Registry: every rostered hull resolves stats, weapons, ordnance, armory
#      slots, a price and a visual key; every gun is a beam; no hull carries a
#      missile or a torpedo.
#   2. The numbers of §1.3 reach the data and the spawned units.
#   3. Each trait in isolation: beam range, half evasion, no ammunition, focus
#      (ramp, cap, reset, lapse), sensors, research prices, purchase and refill
#      prices, dock time, frail hulls, the Mirror and Monitor intercept.
#   4. Determinism: Lyceum on both sides and Lyceum against the Federation
#      replay to the same state hashes.

const Factions = preload("res://scripts/data/Factions.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")
const Lyceum = preload("res://scripts/data/factions/Lyceum.gd")
const ShipVisuals = preload("res://scripts/render/ShipVisuals.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const TacticalScript = preload("res://scripts/ui/TacticalView.gd")
const TacticalScene = preload("res://scenes/TacticalView.tscn")

const SEED: int = 0x5EED_1234
const SECTORS: int = 18

const FED: int = Factions.Id.FEDERATION
const LYC: int = Factions.Id.LYCEUM

const ROSTER: Array = ["CARRIER", "SCOUT", "FIGHTER", "HEAVY_FIGHTER", "GUNSHIP",
	"RECON", "FRIGATE", "DESTROYER", "CRUISER"]
const WING_ROLES: Array = ["SCOUT", "FIGHTER", "HEAVY_FIGHTER", "GUNSHIP", "RECON",
	"FRIGATE", "DESTROYER", "CRUISER"]
const SMALL_CRAFT: Array = ["SCOUT", "FIGHTER", "HEAVY_FIGHTER", "GUNSHIP", "RECON"]
const NPC_HULLS: Array = ["carrier", "support_carrier", "cruiser", "destroyer", "frigate"]
# Every weapons-table key a Lyceum hull can be built from.
const TABLE_KEYS: Array = ["PLAYER_CARRIER", "carrier", "support_carrier",
	"SCOUT", "FIGHTER", "HEAVY_FIGHTER", "GUNSHIP", "RECON",
	"FRIGATE", "DESTROYER", "CRUISER", "frigate", "destroyer", "cruiser"]

const DET_TICKS: int = 240
const DET_CHECKPOINTS: Array = [1, 60, 150, 240]


# Records the draw calls a placeholder makes, in place of a CanvasItem.
class DrawLog extends RefCounted:
	var calls: int = 0

	func draw_line(_a: Vector2, _b: Vector2, _col: Color, _width: float = 1.0) -> void:
		calls += 1

	func draw_arc(_c: Vector2, _r: float, _from: float, _to: float, _n: int,
			_col: Color, _width: float = 1.0) -> void:
		calls += 1

	func draw_circle(_c: Vector2, _r: float, _col: Color) -> void:
		calls += 1


# Stands in for a view at the draw seam: counts Federation blips.
class BlipCanvas extends Node2D:
	var blips: int = 0

	func _draw_federation_ship(_unit_type: String, _carrier_class: int, _pos: Vector2,
			_facing: float, _col: Color, _hull: float, _variant: String) -> void:
		blips += 1


func _init() -> void:
	super("FactionLyceum")


func run() -> void:
	_test_registry()
	_test_numbers()
	_test_placeholders()
	_test_prices()
	_test_units_and_traits()
	_test_screens()
	_test_determinism()
	_cleanup()


# ── Harness ─────────────────────────────────────────────────────────────────

func _handler() -> RefCounted:
	return FactionHulls.handler(LYC)


func _mount() -> Node:
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	(Engine.get_main_loop() as SceneTree).root.add_child(v)
	return v


func _unmount(v: Node) -> void:
	(Engine.get_main_loop() as SceneTree).root.remove_child(v)
	v.free()


func _rng() -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	return rng


func _cleanup() -> void:
	GameManager.local_peer_id = 0
	GameManager.new_campaign(SECTORS, SEED)
	SaveManager.delete_save()


func _first(v: Node, pred: Callable):
	var ids: Array = v._units.keys()
	ids.sort()
	for id: int in ids:
		if pred.call(v._units[id]):
			return v._units[id]
	return null


func _fresh_roster(faction: int) -> void:
	GameManager.local_peer_id = 0
	GameManager.new_campaign(SECTORS, SEED, faction, FED)
	GameManager.wings.clear()
	GameManager.deployed_wing_indices.clear()
	GameManager.reserve_wing_indices.clear()
	GameManager.score = 100000


# ── 1. Registry ─────────────────────────────────────────────────────────────

func _test_registry() -> void:
	var h: RefCounted = _handler()
	eq("the handler reports the Lyceum id", h.faction_id(), LYC)
	eq("the roster is the nine hulls of §1.3", Factions.roles(LYC), ROSTER)
	ok("no bomber is rostered", not FactionHulls.has_role(LYC, "BOMBER"))
	for role_v in ROSTER:
		var role: String = String(role_v)
		ok("%s has a hull definition" % role, not FactionHulls.hull(LYC, role).is_empty())
		ok("%s has a name" % role, Factions.hull_name(LYC, role) != "")
		ok("%s has a visual key" % role,
			ShipVisuals.roster_keys().has(ShipVisuals.visual_key(LYC, role, 1)))
	for role_v in WING_ROLES:
		var role: String = String(role_v)
		var line: Array = FactionHulls.wing_stats(LYC, role, TacticalScript.WING_STATS[role])
		eq("%s stat line is complete" % role, line.size(), 7)
		for i in line.size():
			ok("%s stat %d is positive" % [role, i], float(line[i]) > 0.0)
		var rows: Array = FactionHulls.weapons(LYC, role)
		ok("%s has weapons" % role, not rows.is_empty())
		ok("%s fits the focus slots" % role, rows.size() <= Lyceum.FOCUS_SLOTS)
		eq("%s carries no ordnance" % role, FactionHulls.ordnance(LYC, role), [0, 0, 0])
		var slots: Array = FactionHulls.slot_classes(LYC, role)
		eq("%s has one armory slot per hardpoint" % role, slots.size(), rows.size())
		for s in slots:
			ok("%s slot class %s has variants" % [role, s],
				not (Weapons.WEAPON_VARIANTS.get(String(s), []) as Array).is_empty())
			ok("%s slot class %s is a gun" % [role, s], String(s).contains("CANNON"))
		var wtype: int = int(WingData.WingType[role])
		ok("%s is on sale" % role, CampaignCmds.shop_wing_types(LYC).has(wtype))
	for hull_v in NPC_HULLS:
		var hull: String = String(hull_v)
		eq("NPC %s stat line is complete" % hull,
			FactionHulls.npc_stats(LYC, hull, TacticalScript.ENEMY_STATS[hull]).size(), 8)

	# Every gun is a beam, and nothing carries a missile or a torpedo.
	for key_v in TABLE_KEYS:
		var key: String = String(key_v)
		var rows: Array = FactionHulls.weapons(LYC, key)
		ok("%s table has hardpoints" % key, not rows.is_empty())
		ok("%s table is not the Federation's" % key, rows != Weapons.WEAPONS_TABLE[key])
		for i in rows.size():
			var row: Dictionary = rows[i]
			eq("%s hardpoint %d is a beam" % [key, i], String(row["kind"]), "cannon")
			eq("%s hardpoint %d draws no ammunition" % [key, i],
				String(row["ordnance"]), "none")
			ok("%s hardpoint %d has range, cooldown and damage" % [key, i],
				float(row["range"]) > 0.0 and float(row["cd_max"]) > 0.0
				and float(row["damage_mul"]) > 0.0)

	# The trait numbers of §1.3, as written.
	var t: Dictionary = h.trait_constants()
	approx("beam range", float(t["beam_range_mul"]), 1.25)
	approx("beam evasion", float(t["beam_evasion_mul"]), 0.5)
	approx("focus per second", float(t["focus_per_sec"]), 0.10)
	approx("focus cap", float(t["focus_max_bonus"]), 0.50)
	approx("sensors", float(t["sensor_mul"]), 1.40)
	approx("research", float(t["armory_cost_mul"]), 0.6)
	eq("new wings are Current", int(t["new_wing_model"]), 0)
	approx("frail", float(t["hull_mul"]), 0.75)
	approx("slow small craft: speed", float(t["small_speed_mul"]), 0.88)
	approx("slow small craft: turn", float(t["small_turn_mul"]), 0.90)
	approx("expensive", float(t["cost_mul"]), 1.4)
	approx("slow turnaround", float(t["dock_time_mul"]), 1.5)
	for name in ["mirror_pd_range", "mirror_pd_cooldown", "mirror_pd_chance",
			"monitor_pd_range", "monitor_pd_cooldown", "monitor_pd_chance",
			"archive_sensor_mul", "focus_hold_grace"]:
		ok("trait constant %s is surfaced" % name, float(t.get(name, 0.0)) > 0.0)
	ok("the Monitor is the stronger screen",
		float(t["monitor_pd_range"]) > float(t["mirror_pd_range"])
		and float(t["monitor_pd_chance"]) > float(t["mirror_pd_chance"]))


# ── 2. Numbers ──────────────────────────────────────────────────────────────

func _test_numbers() -> void:
	for role_v in WING_ROLES:
		var role: String = String(role_v)
		var fed: Array = TacticalScript.WING_STATS[role]
		var line: Array = FactionHulls.wing_stats(LYC, role, fed)
		approx("%s detect range is ×1.40" % role, float(line[6]), float(fed[6]) * 1.40)
		if SMALL_CRAFT.has(role):
			approx("%s speed is ×0.88" % role, float(line[0]), float(fed[0]) * 0.88)
			approx("%s turn rate is ×0.90" % role, float(line[5]), float(fed[5]) * 0.90)
		else:
			approx("%s speed is the Federation's" % role, float(line[0]), float(fed[0]))
			approx("%s turn rate is the Federation's" % role, float(line[5]), float(fed[5]))
		approx("%s attack power is the Federation's" % role, float(line[1]), float(fed[1]))
		approx("%s defense is the Federation's" % role, float(line[2]), float(fed[2]))
		var wtype: int = int(WingData.WingType[role])
		eq("%s costs ×1.4" % role, CampaignCmds.wing_cost(LYC, wtype),
			int(round(float(CampaignCmds.WING_COSTS[wtype]) * 1.4)))
	for role_v in ROSTER:
		approx("%s hull is ×0.75" % role_v, FactionHulls.hull_mul(LYC, String(role_v)), 0.75)
	for hull_v in ["cruiser", "destroyer", "frigate"]:
		var hull: String = String(hull_v)
		var fed: Array = TacticalScript.ENEMY_STATS[hull]
		var line: Array = FactionHulls.npc_stats(LYC, hull, fed)
		approx("NPC %s detect range is ×1.40" % hull, float(line[4]), float(fed[4]) * 1.40)
		approx("NPC %s speed is the Federation's" % hull, float(line[0]), float(fed[0]))

	# Beam range: every range in the package is written before the ×1.25.
	approx("the Prism beam reaches 280 × 1.25",
		float(FactionHulls.weapons(LYC, "FIGHTER")[0]["range"]), 350.0)
	approx("the Theorem long beam reaches 960 × 1.25",
		float(FactionHulls.weapons(LYC, "DESTROYER")[0]["range"]), 1200.0)
	approx("the Proof siege lance reaches 900 × 1.25",
		float(FactionHulls.weapons(LYC, "cruiser")[0]["range"]), 1125.0)
	ok("the Theorem long beam covers the destroyer standoff ring",
		float(FactionHulls.weapons(LYC, "DESTROYER")[0]["range"])
		>= float(TacticalScript.ENGAGE_PROFILE["DESTROYER"]["kite_range"]))
	ok("the Lancet lance is an anti-capital weapon",
		float(FactionHulls.weapons(LYC, "HEAVY_FIGHTER")[0].get("bias_capital", 1.0)) > 1.0)

	# Archive: best sensors in the game, weak guns.
	var archive_detect: float = FactionHulls.stat(LYC, "CARRIER", "detect_range", 200.0)
	approx("the Archive sees 200 × 1.40 × 5.75", archive_detect, 1610.0, 0.01)
	for role_v in WING_ROLES:
		var role: String = String(role_v)
		var line: Array = FactionHulls.wing_stats(LYC, role, TacticalScript.WING_STATS[role])
		ok("the Archive out-sees the %s" % role, archive_detect > float(line[6]))
	for f: int in Factions.COUNT:
		for role_v in Factions.roles(f):
			var role: String = String(role_v)
			if role == "CARRIER":
				if f != LYC:
					ok("the Archive out-sees the %s carrier" % Factions.tag(f),
						archive_detect > FactionHulls.stat(f, "CARRIER", "detect_range", 200.0))
				continue
			var line: Array = FactionHulls.wing_stats(f, role, TacticalScript.WING_STATS[role])
			ok("the Archive out-sees the %s %s" % [Factions.tag(f), role],
				archive_detect >= float(line[6]))
	var archive_dps: float = 0.0
	for row: Dictionary in FactionHulls.weapons(LYC, "PLAYER_CARRIER"):
		archive_dps += float(row["damage_mul"]) / float(row["cd_max"])
	var fed_dps: float = 0.0
	for row: Dictionary in Weapons.WEAPONS_TABLE["PLAYER_CARRIER"]:
		fed_dps += float(row["damage_mul"]) / float(row["cd_max"])
	ok("the Archive has weaker guns than the Federation carrier", archive_dps < fed_dps * 0.6)


# ── Placeholders ────────────────────────────────────────────────────────────

func _test_placeholders() -> void:
	var h: RefCounted = _handler()
	for slug in ["carrier", "carrier_escort", "carrier_super", "support_carrier",
			"scout", "fighter", "heavy_fighter", "gunship", "recon",
			"frigate", "destroyer", "cruiser"]:
		var pen := DrawLog.new()
		ok("%s has a placeholder" % slug,
			h.draw_placeholder(pen, String(slug), Vector2(10, 10), 0.7, Color.WHITE, 1))
		ok("%s placeholder draws something simple" % slug, pen.calls >= 1 and pen.calls <= 6)
	for slug in ["transport", "station", "shuttle", "bomber"]:
		var pen := DrawLog.new()
		ok("%s keeps the Federation blip" % slug,
			not h.draw_placeholder(pen, String(slug), Vector2.ZERO, 0.0, Color.WHITE, 1))
		eq("%s draws nothing" % slug, pen.calls, 0)
	# Through the one draw entry point: a prop still ends at the Federation blip.
	var canvas := BlipCanvas.new()
	ShipVisuals.draw_ship(canvas, LYC, "transport", 1, Vector2.ZERO, 0.0, Color.WHITE)
	eq("a Lyceum transport draws the Federation blip", canvas.blips, 1)
	ShipVisuals.draw_ship(canvas, FED, "station", 1, Vector2.ZERO, 0.0, Color.WHITE)
	eq("a Federation station draws the Federation blip", canvas.blips, 2)
	canvas.free()


# ── Research, purchase and refill prices ────────────────────────────────────

func _test_prices() -> void:
	eq("armory price is ×0.6", FactionHulls.armory_cost(LYC, 200), 120)
	eq("armory price rounds", FactionHulls.armory_cost(LYC, 140), 84)
	eq("stock stays free", FactionHulls.armory_cost(LYC, 0), 0)
	eq("the Federation armory price is unchanged", FactionHulls.armory_cost(FED, 200), 200)
	eq("a bought wing is pinned to the Current model", FactionHulls.new_wing_model(LYC, 2), 0)
	eq("the Federation keeps the model it is given", FactionHulls.new_wing_model(FED, 2), 2)

	var railgun: Dictionary = CampaignCmds.find_variant("M_CANNON", "RAILGUN")
	var railgun_cost: int = int(railgun.get("cost", 0))
	var mod_cost: int = int((Weapons.MOD_DEFS["AUTOLOADER"] as Dictionary)["cost"])
	ok("the test variant and mod have a price", railgun_cost > 0 and mod_cost > 0)

	# Federation commander: list prices.
	_fresh_roster(FED)
	eq("Federation armory price", CampaignCmds.armory_price(GameManager, 200), 200)
	eq("Federation variant unlock",
		CampaignCmds.armory_cost(GameManager, ["M_CANNON"], ["RAILGUN"]), railgun_cost)
	ok("Federation buys a mod", CampaignCmds.buy_mod(GameManager, "AUTOLOADER"))
	eq("…at the list price", GameManager.score, 100000 - mod_cost)

	# Lyceum commander: research prices, through the shared command functions.
	_fresh_roster(LYC)
	eq("Lyceum armory price", CampaignCmds.armory_price(GameManager, 200), 120)
	ok("Lyceum buys a mod", CampaignCmds.buy_mod(GameManager, "AUTOLOADER"))
	var paid_mod: int = int(round(float(mod_cost) * 0.6))
	eq("…at ×0.6", GameManager.score, 100000 - paid_mod)

	GameManager.score = 100000
	ok("Lyceum buys a Prism wing",
		CampaignCmds.buy_wing(GameManager, WingData.WingType.FIGHTER, 1))
	var fighter_cost: int = int(round(float(CampaignCmds.WING_COSTS[WingData.WingType.FIGHTER]) * 1.4))
	eq("…at ×1.4", GameManager.score, 100000 - fighter_cost)
	var wing: WingData = GameManager.wings[0]
	eq("the wing is Lyceum", wing.faction, LYC)
	eq("the wing arrives on the Current model", wing.model_variant, 0)
	eq("the wing has the Prism's two armory slots",
		CampaignCmds.slot_classes(wing), ["M_CANNON", "M_CANNON"])
	wing.craft_count = wing.max_craft - 2
	eq("refill is ×1.4 per craft", CampaignCmds.refit_cost(wing, CampaignCmds.REFIT_REFILL),
		int(round(float(CampaignCmds.COST_REFILL_PER_CRAFT) * 1.4)) * 2)
	wing.craft_count = wing.max_craft

	var paid_variant: int = int(round(float(railgun_cost) * 0.6))
	eq("a variant unlock is ×0.6",
		CampaignCmds.armory_cost(GameManager, ["M_CANNON"], ["RAILGUN"]), paid_variant)
	eq("a variant used twice unlocks once",
		CampaignCmds.armory_cost(GameManager, ["M_CANNON", "M_CANNON"],
			["RAILGUN", "RAILGUN"]), paid_variant)
	GameManager.score = 100000
	ok("the armory edit applies", CampaignCmds.armory_apply(GameManager, 0,
		{"choices": ["RAILGUN", "RAILGUN"], "mods": [], "perks": wing.pilot.perks if wing.pilot else []}))
	eq("…and charges the research price", GameManager.score, 100000 - paid_variant)
	eq("an owned variant is free the second time",
		CampaignCmds.armory_cost(GameManager, ["M_CANNON"], ["RAILGUN"]), 0)

	# Every Lyceum wing in the shop can be bought and arrives Current.
	for role_v in WING_ROLES:
		_fresh_roster(LYC)
		GameManager.carrier_class = 2
		var wtype: int = int(WingData.WingType[String(role_v)])
		var price: int = CampaignCmds.wing_cost(LYC, wtype)
		if CampaignCmds.buy_wing(GameManager, wtype, 1):
			eq("%s is charged its price" % role_v, GameManager.score, 100000 - price)
			eq("%s arrives Current" % role_v,
				(GameManager.wings[0] as WingData).model_variant, 0)
	_fresh_roster(LYC)
	ok("no bomber can be bought",
		not CampaignCmds.buy_wing(GameManager, WingData.WingType.BOMBER, 1))
	GameManager.carrier_class = 1


# ── 3. Traits on spawned units ──────────────────────────────────────────────

func _test_units_and_traits() -> void:
	var h: RefCounted = _handler()
	GameManager.local_peer_id = 0
	GameManager.new_campaign(SECTORS, SEED, LYC, FED)
	# The second starting Prism wing flies a Railgun in its first slot, so a
	# variant is seen to stack on the beam.
	var railgun_wing := -1
	for i in GameManager.wings.size():
		var wd: WingData = GameManager.wings[i]
		eq("starting wing %d is Lyceum" % i, wd.faction, LYC)
		ok("starting wing %d is not a bomber" % i, wd.wing_type != WingData.WingType.BOMBER)
		if wd.wing_type == WingData.WingType.FIGHTER:
			railgun_wing = i
	ok("the starting roster has a Prism wing", railgun_wing >= 0)
	if railgun_wing >= 0:
		(GameManager.wings[railgun_wing] as WingData).weapon_choices = ["RAILGUN", ""]
	var v := _mount()

	var carrier = v._units[v._carrier_id]
	ok("the carrier is Lyceum", carrier.traits == h)
	approx("the Archive detect range", carrier.detect_range, 1610.0, 0.01)
	approx("the Archive is frail", carrier.hull_damage_mul, 1.0 / 0.75, 0.0001)
	eq("the Archive has two guns", carrier.weapons.size(), 2)

	var fighter = _first(v, func(u): return u.traits == h and u.unit_type == "FIGHTER" \
		and String(u.weapons[0].get("variant_id", "")) != "RAILGUN")
	var railgunner = _first(v, func(u): return u.traits == h and u.unit_type == "FIGHTER" \
		and String(u.weapons[0].get("variant_id", "")) == "RAILGUN")
	var lancet = _first(v, func(u): return u.traits == h and u.unit_type == "HEAVY_FIGHTER")
	ok("a Prism spawned", fighter != null)
	ok("a Lancet spawned", lancet != null)
	ok("a Railgun Prism spawned", railgunner != null)
	if fighter == null or lancet == null or railgunner == null:
		_unmount(v)
		return
	ok("the view has no bomber",
		_first(v, func(u): return u.unit_type == "BOMBER") == null)

	# Stats, hull, ordnance and weapons on the unit.
	var fed_line: Array = TacticalScript.WING_STATS["FIGHTER"]
	approx("Prism speed", fighter.speed, float(fed_line[0]) * 0.88, 0.01)
	approx("Prism detect range", fighter.detect_range, float(fed_line[6]) * 1.40, 0.01)
	approx("Prism hull is frail", fighter.hull_damage_mul, 1.0 / 0.75, 0.0001)
	eq("Prism carries no ordnance",
		[fighter.max_missiles, fighter.max_ammo, fighter.max_torpedoes], [0, 0, 0])
	eq("Prism has two beams", fighter.weapons.size(), 2)
	approx("Prism beam range on the unit", float(fighter.weapons[0]["range"]), 350.0, 0.01)
	eq("Lancet has three beams", lancet.weapons.size(), 3)
	for u in v._units.values():
		if u.traits != h:
			continue
		for i in u.weapons.size():
			var w: Dictionary = u.weapons[i]
			eq("%s hardpoint %d is a beam" % [u.unit_type, i], String(w["kind"]), "cannon")
			eq("%s hardpoint %d knows its index" % [u.unit_type, i],
				int(w.get(Lyceum._W_INDEX, -1)), i)
	# A variant multiplies the beam and stays a beam.
	var rail: Dictionary = railgunner.weapons[0]
	var rail_def: Dictionary = CampaignCmds.find_variant("M_CANNON", "RAILGUN")
	approx("a variant stacks on the beam range", float(rail["range"]),
		350.0 * float(rail_def["range_mul"]), 0.01)
	eq("a variant beam is still a beam", String(rail["kind"]), "cannon")
	eq("a variant beam still draws no ammunition", String(rail["ordnance"]), "none")
	eq("a variant beam keeps its index", int(rail.get(Lyceum._W_INDEX, -1)), 0)

	# A Federation enemy to shoot at and be shot by.
	var foe = v._new_enemy("cruiser", fighter.position + Vector2(60.0, 0.0), _rng())
	var foe2 = v._new_enemy("cruiser", fighter.position + Vector2(60.0, 40.0), _rng())
	ok("the enemy is Federation", foe.traits == null and foe2.traits == null)
	foe.perk_veteran_crew = false
	foe2.perk_veteran_crew = false
	fighter.perk_veteran_crew = false
	fighter.docked = false
	fighter.cannon_hit_bonus = 0.0
	foe.cannon_hit_bonus = 0.0

	# Frail: a hit costs a third more hull.
	fighter.hull = 1.0
	v._tc_combat._apply_damage(foe, fighter, 0.3)
	approx("a 0.3 hit costs 0.4 hull", fighter.hull, 0.6, 0.0001)
	fighter.hull = 1.0

	# Slow turnaround.
	var fed_dock: float = TacticalScript.REARM_TIME + 0.5 * TacticalScript.REPAIR_TIME_SCALE
	approx("a Federation craft docks for the base time", v._dock_time(foe, 0.5), fed_dock)
	approx("a Lyceum craft docks ×1.5 as long", v._dock_time(fighter, 0.5), fed_dock * 1.5)
	approx("rearm alone is ×1.5 too", v._dock_time(fighter, 0.0),
		TacticalScript.REARM_TIME * 1.5)

	# No ammunition: a beam always can fire and the wing is never dry.
	var beam: Dictionary = fighter.weapons[0]
	var beam2: Dictionary = fighter.weapons[1]
	ok("a beam can fire with empty pools", v._weapon_can_fire(fighter, beam))
	ok("…even one whose row asks for ammunition",
		v._weapon_can_fire(fighter, {"kind": "cannon", "ordnance": "ammo"}))
	ok("a Federation gun with an empty pool cannot",
		not v._weapon_can_fire(foe, {"kind": "cannon", "ordnance": "ammo"}))
	v._sim_tick = 100
	for n in 300:
		v._sim_tick += 1
		foe.hull = 1.0
		v._fire_weapon(fighter, beam, foe)
	eq("300 shots draw nothing",
		[fighter.missiles, fighter.ammo, fighter.torpedoes], [0, 0, 0])
	ok("the craft is not dry", not v._wing_is_dry(fighter))
	ok("the wing never goes WINCHESTER", not v._wing_all_dry(fighter.wing_idx, fighter.team))
	ok("…and is not recalled", fighter.order != TacticalScript.WingOrder.RECALL)
	eq("beams spawn no projectile", v._projectiles.size(), 0)

	# Half evasion: the hook, then the hit rate against an agile target.
	approx("a beam halves the evasion it rolls against",
		h.target_evasion(v, fighter, beam, foe, 0.6), 0.3)
	var foe_defense: float = foe.defense
	var fighter_defense: float = fighter.defense
	var fighter_power: float = fighter.attack_power
	foe.defense = 0.8
	fighter.defense = 0.8
	# A hit that rolls under 0.001 hull is dropped: make every beam hit count.
	fighter.attack_power = 50.0
	var foe_gun: Dictionary = foe.weapons[0]
	var lyc_hits := 0
	var fed_hits := 0
	const SHOTS := 600
	for n in SHOTS:
		v._sim_tick = 2000 + n
		foe.hull = 1.0
		v._fire_weapon(fighter, beam, foe)
		if foe.hull < 1.0:
			lyc_hits += 1
		fighter.hull = 1.0
		v._fire_weapon(foe, foe_gun, fighter)
		if fighter.hull < 1.0:
			fed_hits += 1
	foe.hull = 1.0
	fighter.hull = 1.0
	# Hit chance = 0.75 - evasion × 0.6: 0.27 for a gun, 0.51 for a beam.
	approx("a Federation gun hits an agile target about 27 %",
		float(fed_hits) / float(SHOTS), 0.27, 0.06)
	approx("a beam hits it about 51 %", float(lyc_hits) / float(SHOTS), 0.51, 0.06)
	foe.defense = foe_defense
	fighter.defense = fighter_defense
	fighter.attack_power = fighter_power

	# Focus. One sim second is 30 ticks; the Prism beam cycles in 0.45 s.
	var key: int = SimRand.mix([7, 8, 9])
	fighter.fstate.clear()
	v._sim_tick = 5000
	v._fire_weapon(fighter, beam, foe)
	approx("the first shot has no focus", h.focus_on(v, fighter, beam, foe.id), 0.0)
	var base: float = v._tc_combat._roll_damage(fighter, beam, foe, key)
	ok("the base roll does damage", base > 0.0)
	for step in range(1, 21):
		v._sim_tick = 5000 + step * 15   # a shot every half second
		foe.hull = 1.0
		v._fire_weapon(fighter, beam, foe)
		var want: float = minf(0.5, 0.10 * float(step) * 0.5)
		if step == 2 or step == 6 or step == 10 or step == 20:
			approx("focus after %.1f s" % (float(step) * 0.5),
				h.focus_on(v, fighter, beam, foe.id), want, 0.0001)
			approx("damage after %.1f s" % (float(step) * 0.5),
				v._tc_combat._roll_damage(fighter, beam, foe, key), base * (1.0 + want), 0.0001)
	approx("focus is capped at +50 %", h.focus_on(v, fighter, beam, foe.id), 0.5, 0.0001)
	approx("focus is per beam: the other beam has none",
		h.focus_on(v, fighter, beam2, foe.id), 0.0)
	approx("…and rolls plain damage", v._tc_combat._roll_damage(fighter, beam2, foe, key), base, 0.0001)
	approx("focus does not carry to another target",
		v._tc_combat._roll_damage(fighter, beam, foe2, key), base, 0.0001)
	var h_before: int = v.compute_state_hash()

	# Switching target resets the ramp.
	v._sim_tick += 15
	v._fire_weapon(fighter, beam, foe2)
	approx("a new target starts from nothing", h.focus_on(v, fighter, beam, foe2.id), 0.0)
	approx("the old target's focus is gone", h.focus_on(v, fighter, beam, foe.id), 0.0)
	approx("damage on the old target is plain again",
		v._tc_combat._roll_damage(fighter, beam, foe, key), base, 0.0001)
	ok("focus state is part of the state hash", v.compute_state_hash() != h_before)
	v._sim_tick += 15
	v._fire_weapon(fighter, beam, foe)
	approx("switching back starts from nothing too",
		h.focus_on(v, fighter, beam, foe.id), 0.0)

	# A pause inside the grace keeps the ramp; a longer one loses it.
	fighter.fstate.clear()
	v._sim_tick = 7000
	v._fire_weapon(fighter, beam, foe)
	v._sim_tick = 7040   # 1.33 s later: inside cooldown 0.45 s + grace 1.0 s
	v._fire_weapon(fighter, beam, foe)
	approx("a short pause keeps the ramp",
		h.focus_on(v, fighter, beam, foe.id), 0.10 * 40.0 / 30.0, 0.0001)
	v._sim_tick = 7040 + 90   # 3 s without a shot
	v._fire_weapon(fighter, beam, foe)
	approx("a long pause loses it", h.focus_on(v, fighter, beam, foe.id), 0.0)

	# The beam line is render-only: tracers are not part of the state hash.
	var h_tr: int = v.compute_state_hash()
	var tracers: int = v._tracers.size()
	v._tc_combat._roll_damage(fighter, beam, foe, key)
	ok("a beam hit draws a line", v._tracers.size() > tracers)
	var beam_tr: Dictionary = v._tracers[v._tracers.size() - 1]
	eq("…that stores the shooter's team", int(beam_tr.get("team", -1)), fighter.team)
	eq("…and draws in its side colour, lightened", v._tracer_color(beam_tr),
		v._team_color(fighter.team).lightened(Lyceum._BEAM_LIGHTEN))
	eq("…which does not touch the state hash", v.compute_state_hash(), h_tr)

	# A Federation shooter never reaches any of this.
	var fed_base: float = v._tc_combat._roll_damage(foe, foe_gun, fighter, key)
	for step in 10:
		v._sim_tick += 15
		fighter.hull = 1.0
		v._fire_weapon(foe, foe_gun, fighter)
	approx("a Federation gun does not ramp",
		v._tc_combat._roll_damage(foe, foe_gun, fighter, key), fed_base, 0.0001)
	ok("a Federation unit keeps no trait state", foe.fstate.is_empty())

	_unmount(v)


# ── Screens: Mirror and Monitor ─────────────────────────────────────────────

func _add_projectile(v: Node, kind: String, team: int, pos: Vector2, target_id: int) -> int:
	var pid: int = v._proj_next_id
	v._proj_next_id += 1
	v._projectiles.append({
		"kind": kind, "pid": pid, "pos": pos, "vel": Vector2.ZERO, "speed": 0.0,
		"target_id": target_id, "attacker_id": -1, "team": team,
		"ttl": 30.0, "life": 30.0, "damage_mul": 1.0, "bias_capital": 1.0,
		"bias_fighter": 1.0, "homing_turn": 0.0, "variant_id": "",
	})
	return pid


# Offer `tries` hostile projectiles of `kind`, one at a time, `dist` px from
# screen `u`, each on a tick where it is ready. Returns [attempts, kills].
func _offer(v: Node, h: RefCounted, u, kind: String, team: int, dist: float,
		tries: int) -> Array:
	var attempts := 0
	var kills := 0
	for n in tries:
		v._projectiles.clear()
		v._sim_tick += 60
		_add_projectile(v, kind, team, u.position + Vector2(dist, 0.0), u.id)
		var before: int = int(u.fstate.get(Lyceum._K_PD, 0))
		h.on_tick(v, TacticalScript.SIM_DT)
		if int(u.fstate.get(Lyceum._K_PD, 0)) != before:
			attempts += 1
		if v._projectiles.is_empty():
			kills += 1
	v._projectiles.clear()
	return [attempts, kills]


func _test_screens() -> void:
	var h: RefCounted = _handler()
	GameManager.local_peer_id = 0
	GameManager.new_campaign(SECTORS, SEED, FED, LYC)
	var v := _mount()
	eq("no projectile is in flight at the start", v._projectiles.size(), 0)

	# Far from the sector's own garrison, so only these hulls are in reach.
	var far := Vector2(90000.0, 90000.0)
	var archive = v._new_enemy("carrier", far + Vector2(0.0, 6000.0), _rng())
	ok("the NPC carrier is Lyceum", archive.traits == h)
	eq("the NPC Archive has two guns", archive.weapons.size(), 2)
	var mirror = v._spawner._new_enemy_wing("GUNSHIP", archive, 0, _rng())
	var lens = v._spawner._new_enemy_wing("SCOUT", archive, 1, _rng())
	var null_craft = v._spawner._new_enemy_wing("RECON", archive, 2, _rng())
	var monitor = v._new_enemy("frigate", far + Vector2(0.0, -6000.0), _rng())
	var theorem = v._new_enemy("destroyer", far + Vector2(6000.0, 12000.0), _rng())
	var proof = v._new_enemy("cruiser", far + Vector2(-6000.0, 12000.0), _rng())
	mirror.position = far
	mirror.docked = false

	for u in [mirror, lens, null_craft, monitor, theorem, proof, archive]:
		ok("%s is Lyceum" % u.unit_type, u.traits == h)
		approx("%s is frail" % u.unit_type, u.hull_damage_mul, 1.0 / 0.75, 0.0001)
		eq("%s carries no ordnance" % u.unit_type,
			[u.max_missiles, u.max_ammo, u.max_torpedoes], [0, 0, 0])
		for w: Dictionary in u.weapons:
			eq("%s fires only beams" % u.unit_type, String(w["kind"]), "cannon")
			ok("%s beams always can fire" % u.unit_type, v._weapon_can_fire(u, w))
	eq("the Mirror has two beams", mirror.weapons.size(), 2)
	eq("the Lens has one beam", lens.weapons.size(), 1)
	eq("the Null has two beams", null_craft.weapons.size(), 2)
	eq("the Monitor has three beams", monitor.weapons.size(), 3)
	eq("the Theorem has three beams", theorem.weapons.size(), 3)
	eq("the Proof has three beams", proof.weapons.size(), 3)
	approx("the Theorem long beam on the unit", float(theorem.weapons[0]["range"]), 1200.0, 0.01)
	approx("the Lens sees 1000 × 1.40", lens.detect_range, 1400.0, 0.01)
	approx("the NPC Monitor sees ×1.40", monitor.detect_range,
		float(TacticalScript.ENEMY_STATS["frigate"][4]) * 1.40, 0.01)

	# Mirror: a hostile missile inside 320 px.
	v._sim_tick = 1000
	const TRIES := 80
	var r: Array = _offer(v, h, mirror, "missile", 0, 200.0, TRIES)
	eq("the Mirror tries every missile in range", int(r[0]), TRIES)
	approx("the Mirror stops about 55 % of them",
		float(r[1]) / float(TRIES), Lyceum.MIRROR_PD_CHANCE, 0.15)
	r = _offer(v, h, mirror, "torpedo", 0, 200.0, TRIES)
	eq("the Mirror tries every torpedo in range", int(r[0]), TRIES)
	ok("the Mirror stops torpedoes", int(r[1]) > TRIES / 4)
	r = _offer(v, h, mirror, "missile", 0, 400.0, 20)
	eq("the Mirror ignores a missile out of range", r, [0, 0])
	r = _offer(v, h, mirror, "missile", 1, 200.0, 20)
	eq("the Mirror ignores its own side's missiles", r, [0, 0])
	r = _offer(v, h, mirror, "bolt", 0, 200.0, 40)
	eq("the Mirror never touches another projectile kind", r, [0, 0])
	mirror.docked = true
	r = _offer(v, h, mirror, "missile", 0, 200.0, 20)
	eq("a docked Mirror does not screen", r, [0, 0])
	mirror.docked = false

	# Cooldown: one attempt, then nothing until it has passed.
	v._projectiles.clear()
	v._sim_tick += 60
	_add_projectile(v, "missile", 0, mirror.position + Vector2(100.0, 0.0), mirror.id)
	_add_projectile(v, "missile", 0, mirror.position + Vector2(120.0, 0.0), mirror.id)
	_add_projectile(v, "missile", 0, mirror.position + Vector2(140.0, 0.0), mirror.id)
	h.on_tick(v, TacticalScript.SIM_DT)
	var left: int = v._projectiles.size()
	ok("one attempt stops at most one missile", left >= 2)
	var ready: int = int(mirror.fstate[Lyceum._K_PD])
	eq("the next attempt is one cooldown away", ready,
		v._sim_tick + int(ceil(Lyceum.MIRROR_PD_COOLDOWN / TacticalScript.SIM_DT)))
	v._sim_tick = ready - 1
	h.on_tick(v, TacticalScript.SIM_DT)
	eq("nothing happens during the cooldown", v._projectiles.size(), left)
	eq("…and the cooldown is not restarted", int(mirror.fstate[Lyceum._K_PD]), ready)
	v._sim_tick = ready
	h.on_tick(v, TacticalScript.SIM_DT)
	ok("the next attempt comes when it is over", int(mirror.fstate[Lyceum._K_PD]) > ready)

	# The nearest hostile is the one engaged.
	var nearest_first := true
	for n in 30:
		v._projectiles.clear()
		v._sim_tick += 60
		var far_pid: int = _add_projectile(v, "missile", 0,
			mirror.position + Vector2(250.0, 0.0), mirror.id)
		_add_projectile(v, "bolt", 0, mirror.position + Vector2(20.0, 0.0), mirror.id)
		_add_projectile(v, "missile", 0, mirror.position + Vector2(0.0, 90.0), mirror.id)
		h.on_tick(v, TacticalScript.SIM_DT)
		var far_left := false
		var other_left := false
		for p: Dictionary in v._projectiles:
			if int(p["pid"]) == far_pid:
				far_left = true
			if String(p["kind"]) == "bolt":
				other_left = true
		if not far_left or not other_left:
			nearest_first = false
	ok("the nearest missile goes first, other kinds stay", nearest_first)

	# Monitor: longer reach, better odds.
	r = _offer(v, h, monitor, "missile", 0, 400.0, TRIES)
	eq("the Monitor reaches a missile at 400 px", int(r[0]), TRIES)
	approx("the Monitor stops about 65 % of them",
		float(r[1]) / float(TRIES), Lyceum.MONITOR_PD_CHANCE, 0.15)
	r = _offer(v, h, monitor, "missile", 0, 600.0, 20)
	eq("the Monitor ignores a missile past 520 px", r, [0, 0])
	r = _offer(v, h, monitor, "bolt", 0, 100.0, 40)
	eq("the Monitor never touches another projectile kind", r, [0, 0])

	# The other hulls do not screen.
	for u in [lens, null_craft, theorem, proof, archive]:
		u.docked = false
		r = _offer(v, h, u, "missile", 0, 100.0, 10)
		eq("the %s is not a screen" % u.unit_type, r, [0, 0])

	# The same replayed: the intercept roll is keyed on synchronized state.
	mirror.fstate.clear()
	v._sim_tick = 9000
	var first: Array = _offer(v, h, mirror, "missile", 0, 200.0, 40)
	mirror.fstate.clear()
	v._sim_tick = 9000
	v._proj_next_id -= 40
	var second: Array = _offer(v, h, mirror, "missile", 0, 200.0, 40)
	eq("the same ticks and ids give the same intercepts", second, first)

	# In the running sim: the hook is reached from the tick, before the
	# projectiles move.
	v._projectiles.clear()
	monitor.fstate.clear()
	_add_projectile(v, "missile", 0, monitor.position + Vector2(300.0, 0.0), -1)
	v.sim_step_once()
	ok("a sim step runs the screen", monitor.fstate.has(Lyceum._K_PD))

	_unmount(v)


# ── 4. Determinism ──────────────────────────────────────────────────────────

func _busiest_sector() -> int:
	var pick := 0
	var best := -1
	for i in WarStateManager.sectors.size():
		var s: SectorData = WarStateManager.sectors[i]
		var score: int = int(s.enemy_fleet.get("carriers", 0)) * 10 \
			+ int(s.enemy_fleet.get("support_carriers", 0)) * 5 \
			+ int(s.enemy_fleet.get("cruisers", 0)) + int(s.friendly_fleet.get("frigates", 0))
		if score > best:
			best = score
			pick = i
	return pick


# Fly the local fleet into a melee in the busiest sector. Records the state
# hash at each checkpoint, and what the Lyceum units did on the way.
func _run_brawl(player_faction: int, enemy_faction: int) -> Dictionary:
	GameManager.local_peer_id = 0
	GameManager.new_campaign(SECTORS, SEED, player_faction, enemy_faction)
	var sector: int = _busiest_sector()
	GameManager.current_sector_idx = sector
	WarStateManager.set_current_sector(sector)
	var v := _mount()
	var out: Dictionary = {"hashes": [], "units": v._units.size(), "damage": 0.0,
		"lyceum": 0, "lyceum_ordnance": 0, "projectiles": 0, "focused": 0,
		"screened": 0, "dry": 0}
	for t in range(1, DET_TICKS + 1):
		if t == 2:
			# Drop every team-0 unit beside the team-1 centroid.
			var ids: Array = v._units.keys()
			ids.sort()
			var centre := Vector2.ZERO
			var count := 0
			for id: int in ids:
				if v._units[id].team == 1:
					centre += v._units[id].position
					count += 1
			if count > 0:
				centre /= float(count)
			var k := 0
			for id: int in ids:
				if v._units[id].team == 0:
					v._units[id].position = centre + Vector2(
						300.0 + 12.0 * float(k % 9), 14.0 * float(k / 9))
					k += 1
		if t == 3:
			for i in 40:
				v.apply_command_external(CommandDataScript.launch_wing(i))
		if t == 6:
			for i in 40:
				v.apply_command_external(CommandDataScript.set_order(i, 1))   # ATTACK
		v.sim_step_once()
		out["projectiles"] = int(out["projectiles"]) + v._projectiles.size()
		for p: Dictionary in v._projectiles:
			var shooter = v._units.get(int(p["attacker_id"]), null)
			if shooter != null and int(shooter.faction) == LYC and shooter.traits != null:
				out["lyceum_ordnance"] = int(out["lyceum_ordnance"]) + 1
		if DET_CHECKPOINTS.has(t):
			(out["hashes"] as Array).append(v.compute_state_hash())
	for u in v._units.values():
		out["damage"] = float(out["damage"]) + (1.0 - float(u.hull))
		if int(u.faction) != LYC or u.traits == null:
			continue
		out["lyceum"] = int(out["lyceum"]) + 1
		if u.fstate.has(Lyceum._K_TARGET[0]):
			out["focused"] = int(out["focused"]) + 1
		if u.fstate.has(Lyceum._K_PD):
			out["screened"] = int(out["screened"]) + 1
		if u.is_wing and v._wing_is_dry(u):
			out["dry"] = int(out["dry"]) + 1
	_unmount(v)
	return out


func _test_determinism() -> void:
	# Lyceum on both sides.
	var a: Dictionary = _run_brawl(LYC, LYC)
	ok("the Lyceum brawl has units", int(a["units"]) > 20)
	ok("the Lyceum brawl has Lyceum units", int(a["lyceum"]) > 10)
	ok("the Lyceum brawl does damage", float(a["damage"]) > 0.5)
	ok("beams build focus in the running sim", int(a["focused"]) > 0)
	eq("no Lyceum hull launches a missile or a torpedo", int(a["lyceum_ordnance"]), 0)
	eq("a Lyceum against Lyceum battle has no projectile at all", int(a["projectiles"]), 0)
	eq("no Lyceum wing is dry", int(a["dry"]), 0)
	ok("the hash moves with the sim", a["hashes"][0] != a["hashes"][DET_CHECKPOINTS.size() - 1])
	var a2: Dictionary = _run_brawl(LYC, LYC)
	eq("Lyceum against Lyceum replays to the same hashes", a2["hashes"], a["hashes"])

	# Lyceum against the Federation, each way round.
	var b: Dictionary = _run_brawl(LYC, FED)
	ok("the mixed brawl does damage", float(b["damage"]) > 0.5)
	eq("Lyceum launches nothing against the Federation", int(b["lyceum_ordnance"]), 0)
	ok("the Federation side launches missiles or torpedoes", int(b["projectiles"]) > 0)
	ok("a mixed game is not the Lyceum mirror game", b["hashes"] != a["hashes"])
	var b2: Dictionary = _run_brawl(LYC, FED)
	eq("Lyceum against the Federation replays to the same hashes", b2["hashes"], b["hashes"])

	var c: Dictionary = _run_brawl(FED, LYC)
	ok("the reversed brawl does damage", float(c["damage"]) > 0.5)
	eq("an enemy Lyceum fleet launches nothing", int(c["lyceum_ordnance"]), 0)
	var c2: Dictionary = _run_brawl(FED, LYC)
	eq("the Federation against Lyceum replays to the same hashes", c2["hashes"], c["hashes"])
