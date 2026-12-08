extends "res://tests/TestBase.gd"

# Work package F1 — the Cave Cats (specs/factions.md §1.2).
#
#   1. Registry      every rostered hull resolves stats, weapons, ordnance, slot
#                    classes and a visual key
#   2. Hull numbers  thin hulls, short sensors, fast small craft, claws, weak
#                    point defence, no guided weapons on small craft
#   3. Spawned fleet the numbers reach live units; no PD curtain, no Long Lance
#   4. Pounce        the 600 px gate, the commit window, speed and damage, the
#                    2.5 s duration, the 12 s cooldown, the wing joining in
#   5. Blood scent   +8 % per wing kill, capped at +40 %, washed off on docking
#   6. Dark-sight    cloaked units inside 450 px are exposed
#   7. Weak PD       a Cave Cats point-defence bubble stops fewer warheads
#   8. Rockets       unguided, short-ranged, fast; torpedoes to the rest of the sim
#   9. Postures      Whisker and Ravager close in, the Pride Ship circles
#  10. Placeholders  one simple silhouette per hull, render-only
#  11. Determinism   Cave Cats on both sides, and Cave Cats vs Federation, replay
#                    to the same state hashes

const Factions = preload("res://scripts/data/Factions.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")
const CaveCats = preload("res://scripts/data/factions/CaveCats.gd")
const ShipVisuals = preload("res://scripts/render/ShipVisuals.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const TacticalScript = preload("res://scripts/ui/TacticalView.gd")
const TacticalScene = preload("res://scenes/TacticalView.tscn")

const SEED: int = 0x5EED_1234
const SECTORS: int = 18
const HUMAN := 0

const FED: int = Factions.Id.FEDERATION
const CAT: int = Factions.Id.CAVE_CATS

const DT: float = TacticalScript.SIM_DT

const SMALL: Array = ["SCOUT", "FIGHTER", "HEAVY_FIGHTER", "BOMBER"]
const ESCORTS: Array = ["FRIGATE", "DESTROYER", "CRUISER"]
const CAPITAL_TABLES: Array = ["FRIGATE", "frigate", "DESTROYER", "destroyer",
	"CRUISER", "cruiser", "PLAYER_CARRIER", "carrier", "support_carrier"]
const NPC_HULLS: Array = ["carrier", "support_carrier", "cruiser", "destroyer", "frigate"]
const SLUGS: Array = ["scout", "fighter", "heavy_fighter", "bomber", "frigate",
	"destroyer", "cruiser", "carrier_escort", "carrier", "carrier_super",
	"support_carrier"]

# The hull's own hardpoint list, before the faction-wide multipliers.
const RAW: Dictionary = {
	"SCOUT": CaveCats._WHISKER, "FIGHTER": CaveCats._CLAW,
	"HEAVY_FIGHTER": CaveCats._FANG, "BOMBER": CaveCats._MAUL,
	"FRIGATE": CaveCats._PROWLER, "DESTROYER": CaveCats._RAVAGER,
	"CRUISER": CaveCats._PRIDE_SHIP, "CARRIER": CaveCats._DEN_SHIP,
}


# Stands in for a CanvasItem: records what a placeholder draws.
class Recorder extends RefCounted:
	var polylines: Array = []
	var lines: Array = []

	func draw_polyline(points: PackedVector2Array, color: Color, width: float = -1.0,
			_antialiased: bool = false) -> void:
		polylines.append([points, color, width])

	func draw_line(from: Vector2, to: Vector2, color: Color, width: float = -1.0,
			_antialiased: bool = false) -> void:
		lines.append([from, to, color, width])


var h: RefCounted = null   # the Cave Cats handler


func _init() -> void:
	super("FactionCaveCats")


func run() -> void:
	h = FactionHulls.handler(CAT)
	_test_registry()
	_test_hull_numbers()
	_test_spawned_fleet()
	_test_pounce()
	_test_blood_scent()
	_test_dark_sight()
	_test_weak_point_defence()
	_test_rockets()
	_test_postures()
	_test_placeholders()
	_test_determinism()
	_cleanup()


# ── Harness ─────────────────────────────────────────────────────────────────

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
	GameManager.local_peer_id = HUMAN
	GameManager.new_campaign(SECTORS, SEED)
	GameManager.set_default_loadout()
	SaveManager.delete_save()


# A campaign whose local commander flies one wing of every Cave Cats hull.
func _campaign(player_faction: int, enemy_faction: int, full_roster: bool = true) -> void:
	GameManager.local_peer_id = HUMAN
	GameManager.new_campaign(SECTORS, SEED, player_faction, enemy_faction)
	if not full_roster:
		GameManager.set_default_loadout()
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242
	var names: Dictionary = {}
	var callsigns: Dictionary = {}
	var wings: Array = []
	var bay := 0
	for role_v in SMALL + ESCORTS:
		var wtype: int = int(WingData.WingType[String(role_v)])
		var w := WingData.new()
		w.wing_type = wtype
		w.faction = player_faction
		w.bay_index = bay
		bay += int(WingData.BAY_SLOTS[wtype])
		w.craft_count = int(WingData.FIXED_CRAFT[wtype])
		w.max_craft = w.craft_count
		w.pilot = GameManager._new_pilot(rng, names, callsigns, w.is_capital())
		wings.append(w)
	# In place: the commander's PlayerState shares these arrays.
	GameManager.wings.clear()
	GameManager.wings.append_array(wings)
	GameManager.deployed_wing_indices.clear()
	GameManager.deployed_wing_indices.append_array(range(wings.size()))
	GameManager.reserve_wing_indices.clear()


# The local commander's craft of a type (craft 0 is the wing leader).
func _craft(v: Node, unit_type: String, craft_idx: int = 0):
	var ids: Array = v._units.keys()
	ids.sort()
	for id: int in ids:
		var u = v._units[id]
		if u.is_wing and not u.ai_controlled and u.unit_type == unit_type \
				and u.craft_idx == craft_idx:
			return u
	return null


func _cannon_of(u) -> Dictionary:
	for w: Dictionary in u.weapons:
		if String(w["kind"]) == "cannon":
			return w
	return {}


func _rockets_of(u) -> Array:
	var out: Array = []
	for w: Dictionary in u.weapons:
		if w.get("rocket", false):
			out.append(w)
	return out


# Put a whole wing at `pos`, flying, with clean trait state.
func _stage_wing(v: Node, leader, pos: Vector2) -> Array:
	var craft: Array = v._wing_craft(leader.wing_idx, leader.team)
	for c in craft:
		c.position = pos + Vector2(0.0, 6.0 * float(c.craft_idx))
		c.velocity = Vector2.ZERO
		c.docked = false
		_calm(c)
	return craft


# Drop any pounce / scent state, giving the craft its own speed back.
func _calm(c) -> void:
	if c.fstate.has(CaveCats.K_POUNCE_SPEED):
		c.speed = float(c.fstate[CaveCats.K_POUNCE_SPEED])
	c.fstate.clear()


func _tick(v: Node, steps: int) -> void:
	for _i in steps:
		h.on_tick(v, DT)


# ── 1. Registry ─────────────────────────────────────────────────────────────

func _test_registry() -> void:
	eq("the handler is the Cave Cats package", h.faction_id(), CAT)
	ok("it is a live faction (it has traits)", FactionHulls.traits(CAT) == h)
	var roles: Array = Factions.roles(CAT)
	eq("the roster has eight hulls", roles.size(), 8)
	for role_v in roles:
		var role: String = String(role_v)
		ok("%s has a hull definition" % role, h.hulls().has(role))
		ok("%s has a name" % role, Factions.hull_name(CAT, role) != "")
		var key: String = ShipVisuals.visual_key(CAT, role, 1)
		eq("%s visual key" % role, key, "cave_cats/%s" % role.to_lower())
		ok("%s visual key is a roster key" % role, ShipVisuals.roster_keys().has(key))
		var rec := Recorder.new()
		ok("%s has a placeholder" % role, h.draw_placeholder(
			rec, ShipVisuals.role_slug(role, 1), Vector2.ZERO, 0.0, Color.WHITE, 1))
	for hull_role in h.hulls():
		ok("hull %s is on the roster" % hull_role, roles.has(hull_role))
	ok("no gunship", not roles.has("GUNSHIP"))
	ok("no stealth craft", not roles.has("RECON"))

	for role_v in SMALL + ESCORTS:
		var role: String = String(role_v)
		eq("%s stat line is complete" % role,
			FactionHulls.wing_stats(CAT, role, TacticalScript.WING_STATS[role]).size(), 7)
		var rows: Array = FactionHulls.weapons(CAT, role)
		ok("%s has weapons" % role, not rows.is_empty())
		eq("%s uses its own hardpoint list" % role, rows.size(), (RAW[role] as Array).size())
		eq("%s ordnance has three pools" % role, FactionHulls.ordnance(CAT, role).size(), 3)
		var slots: Array = FactionHulls.slot_classes(CAT, role)
		eq("%s has one slot class per hardpoint" % role, slots.size(), rows.size())
		for i in mini(slots.size(), rows.size()):
			var slot: String = String(slots[i])
			var kind: String = String(rows[i]["kind"])
			ok("%s slot %d (%s) is an armory class" % [role, i, slot],
				Weapons.WEAPON_VARIANTS.has(slot))
			var fits: bool = slot.contains("CANNON") if kind == "cannon" \
				else slot.contains(kind.to_upper())
			ok("%s slot %d (%s) fits its %s" % [role, i, slot, kind], fits)
	for hull_v in NPC_HULLS:
		var hull: String = String(hull_v)
		eq("NPC %s stat line is complete" % hull,
			FactionHulls.npc_stats(CAT, hull, TacticalScript.ENEMY_STATS[hull]).size(), 8)
		ok("NPC %s has weapons" % hull, not FactionHulls.weapons(CAT, hull).is_empty())
	for key_v in ["PLAYER_CARRIER", "carrier", "support_carrier"]:
		eq("%s flies the Den Ship battery" % key_v,
			FactionHulls.weapons(CAT, String(key_v)).size(), CaveCats._DEN_SHIP.size())

	# Every trait number is a named constant, surfaced for tools.
	var t: Dictionary = h.trait_constants()
	for name_v in ["small_craft_speed_mul", "small_craft_turn_mul", "claw_damage_mul",
			"claw_range_mul", "hull_mul", "detect_mul", "dark_sight_range",
			"pounce_min_range", "pounce_max_range", "pounce_speed_mul",
			"pounce_damage_mul", "pounce_duration", "pounce_cooldown",
			"blood_scent_per_kill", "blood_scent_max", "pd_fire_mul", "rocket_range",
			"rocket_speed", "rocket_ttl"]:
		ok("trait constant %s is surfaced" % name_v, t.has(name_v))
	approx("speed ×1.15", float(t["small_craft_speed_mul"]), 1.15)
	approx("turn ×1.10", float(t["small_craft_turn_mul"]), 1.10)
	approx("claws ×1.35 damage", float(t["claw_damage_mul"]), 1.35)
	approx("claws ×0.75 range", float(t["claw_range_mul"]), 0.75)
	approx("hull ×0.80", float(t["hull_mul"]), 0.80)
	approx("sensors ×0.80", float(t["detect_mul"]), 0.80)
	approx("dark-sight 450 px", float(t["dark_sight_range"]), 450.0)
	approx("pounce from more than 600 px", float(t["pounce_min_range"]), 600.0)
	approx("pounce speed ×1.5", float(t["pounce_speed_mul"]), 1.5)
	approx("pounce damage ×1.5", float(t["pounce_damage_mul"]), 1.5)
	approx("pounce lasts 2.5 s", float(t["pounce_duration"]), 2.5)
	approx("pounce cooldown 12 s", float(t["pounce_cooldown"]), 12.0)
	approx("blood scent +8 % per kill", float(t["blood_scent_per_kill"]), 0.08)
	approx("blood scent max +40 %", float(t["blood_scent_max"]), 0.40)
	approx("point defence ×0.6", float(t["pd_fire_mul"]), 0.6)


# ── 2. Hull numbers ─────────────────────────────────────────────────────────

func _test_hull_numbers() -> void:
	for role_v in Factions.roles(CAT):
		var role: String = String(role_v)
		approx("%s hull points ×0.80" % role, FactionHulls.hull_mul(CAT, role), 0.80)
		approx("%s detect range ×0.80" % role,
			FactionHulls.stat_mul(CAT, role, "detect_range"), 0.80)
		approx("%s sees cloaks inside 450 px" % role,
			FactionHulls.cloak_reveal_range(CAT, role), 450.0)
	for role_v in SMALL:
		var role: String = String(role_v)
		var fed: Array = TacticalScript.WING_STATS[role]
		var line: Array = FactionHulls.wing_stats(CAT, role, fed)
		approx("%s speed ×1.15" % role, float(line[0]), float(fed[0]) * 1.15)
		approx("%s turn rate ×1.10" % role, float(line[5]), float(fed[5]) * 1.10)
		approx("%s attack power is the Federation's" % role, float(line[1]), float(fed[1]))
		eq("%s carries no missiles" % role, int(FactionHulls.ordnance(CAT, role)[0]), 0)
		for row: Dictionary in FactionHulls.weapons(CAT, role):
			ok("%s has no guided weapon" % role, String(row["kind"]) != "missile")
			if String(row["kind"]) == "torpedo":
				ok("%s torpedo-kind hardpoint is a rocket pod" % role, row.get("rocket", false))
				approx("…that never homes", float(row["torpedo_turn_mul"]), 0.0)
	approx("the Den Ship is faster than a Federation carrier",
		FactionHulls.stat(CAT, "CARRIER", "speed", 28.0), 28.0 * CaveCats.DEN_SHIP_SPEED_MUL)
	ok("…by a real margin", CaveCats.DEN_SHIP_SPEED_MUL > 1.1)
	ok("the Prowler is a fast raider", FactionHulls.stat_mul(CAT, "FRIGATE", "speed") > 1.1)

	# Claws on every cannon of every hull; weak PD on capital hulls only.
	for key_v in SMALL + CAPITAL_TABLES:
		var key: String = String(key_v)
		var raw: Array = RAW[FactionHulls.role_of(key)]
		var rows: Array = FactionHulls.weapons(CAT, key)
		var capital: bool = CAPITAL_TABLES.has(key)
		for i in mini(rows.size(), raw.size()):
			var row: Dictionary = rows[i]
			var base: Dictionary = raw[i]
			var tag: String = "%s hardpoint %d" % [key, i]
			var pd: float = 0.6 if capital else 1.0
			match String(row["kind"]):
				"cannon":
					approx("%s claw damage ×1.35" % tag, float(row["damage_mul"]),
						float(base["damage_mul"]) * 1.35)
					approx("%s claw range ×0.75" % tag, float(row["range"]),
						float(base["range"]) * 0.75)
					approx("%s anti-fighter fire ×%.1f" % [tag, pd],
						float(row.get("bias_fighter", 1.0)),
						float(base.get("bias_fighter", 1.0)) * pd)
				"missile":
					ok("%s: only a capital carries a rack" % tag, capital)
					approx("%s rack range is untouched" % tag, float(row["range"]),
						float(base["range"]))
					approx("%s anti-fighter fire ×0.6" % tag, float(row["bias_fighter"]),
						float(base["bias_fighter"]) * 0.6)
				"torpedo":
					approx("%s rocket range is untouched" % tag, float(row["range"]),
						CaveCats.ROCKET_RANGE)
					approx("%s rocket damage is untouched" % tag, float(row["damage_mul"]),
						CaveCats.ROCKET_DAMAGE_MUL)
	# Against the Federation hull of the same role.
	var fed_gun: Dictionary = Weapons.WEAPONS_TABLE["FIGHTER"][0]
	var claw_gun: Dictionary = FactionHulls.weapons(CAT, "FIGHTER")[0]
	approx("a Claw gun hits ×1.35 a Federation fighter's", float(claw_gun["damage_mul"]),
		float(fed_gun["damage_mul"]) * 1.35)
	approx("…at ×0.75 its range", float(claw_gun["range"]), float(fed_gun["range"]) * 0.75)

	# Roster notes.
	for row: Dictionary in FactionHulls.weapons(CAT, "DESTROYER"):
		eq("the Ravager is all guns (no long-range salvo)", String(row["kind"]), "cannon")
	var beam := 0
	for row: Dictionary in FactionHulls.weapons(CAT, "CRUISER"):
		eq("the Pride Ship is all guns", String(row["kind"]), "cannon")
		if absf(absf(float(row["arc_center"])) - PI / 2.0) < 0.01:
			beam += 1
	ok("the Pride Ship fights on the broadside", beam >= 4)
	var den_fore := 0.0
	var den_rest := 0.0
	for row: Dictionary in FactionHulls.weapons(CAT, "PLAYER_CARRIER"):
		if absf(float(row["arc_center"])) < 0.01:
			den_fore += float(row["damage_mul"]) / float(row["cd_max"])
		else:
			den_rest += float(row["damage_mul"]) / float(row["cd_max"])
		ok("the Den Ship has no stern gun", absf(float(row["arc_center"])) < 2.0)
	ok("the Den Ship is forward-heavy", den_fore > den_rest)
	eq("the Maul carries four rocket pods",
		FactionHulls.weapons(CAT, "BOMBER").filter(
			func(r): return r.get("rocket", false)).size(), 4)
	ok("the Maul's rockets are short-ranged (it must get close)",
		CaveCats.ROCKET_RANGE < float(Weapons.WEAPONS_TABLE["BOMBER"][4]["range"]) * 0.5)


# ── 3. Spawned fleet ────────────────────────────────────────────────────────

func _test_spawned_fleet() -> void:
	_campaign(CAT, CAT)
	var v := _mount()
	var carrier = v._units[v._carrier_id]
	eq("the carrier is a Cave Cats hull", int(carrier.faction), CAT)
	eq("the Den Ship has no PD curtain", int(carrier.pd_bubble_charges), 0)
	approx("the Den Ship's speed", carrier.speed, 28.0 * CaveCats.DEN_SHIP_SPEED_MUL)
	approx("the Den Ship's sensors", carrier.detect_range, 200.0 * 0.80)
	for role_v in SMALL + ESCORTS:
		ok("the fleet fields a %s" % role_v, _craft(v, String(role_v)) != null)
	var seen := 0
	for u in v._units.values():
		if int(u.faction) != CAT:
			continue
		seen += 1
		approx("unit %d (%s) sees cloaks inside 450 px" % [u.id, u.unit_type],
			u.cloak_reveal_range, 450.0)
		ok("unit %d (%s) starts with no trait state" % [u.id, u.unit_type],
			u.fstate.is_empty())
	ok("the fleet spawned", seen > 20)

	var fighter = _craft(v, "FIGHTER")
	var fed_line: Array = TacticalScript.WING_STATS["FIGHTER"]
	approx("a Claw's speed", fighter.speed, float(fed_line[0]) * 1.15)
	approx("a Claw's turn rate", fighter.turn_rate, float(fed_line[5]) * 1.10)
	approx("a Claw's sensors", fighter.detect_range, float(fed_line[6]) * 0.80)
	approx("a Claw takes ×1.25 damage (hull ×0.80)", fighter.hull_damage_mul, 1.25)
	eq("a Claw has no missiles", [fighter.missiles, fighter.max_missiles], [0, 0])
	approx("a Claw's gun range", float(_cannon_of(fighter)["range"]),
		float(Weapons.WEAPONS_TABLE["FIGHTER"][0]["range"]) * 0.75)
	var foe = v._new_enemy("cruiser", fighter.position + Vector2(80.0, 0.0), _rng())
	fighter.hull = 1.0
	v._tc_combat._apply_damage(foe, fighter, 0.2)
	approx("a 0.20 hit costs a thin hull 0.25", fighter.hull, 0.75, 0.0001)

	var ravager = _craft(v, "DESTROYER")
	eq("a Ravager has no Long Lance Salvo", int(ravager.salvo_charges), 0)
	for w: Dictionary in ravager.weapons:
		eq("a Ravager mounts only guns", String(w["kind"]), "cannon")
	var maul = _craft(v, "BOMBER")
	eq("a Maul carries rockets in its torpedo pool", int(maul.max_torpedoes), 12)
	eq("a Maul keeps its bombing-run charge", int(maul.salvo_charges), 1)
	approx("a Maul commits its salvo from rocket range", v._tc_combat._bomber_torpedo_range(maul),
		CaveCats.ROCKET_RANGE)

	# NPC hulls of a Cave Cats side.
	eq("an NPC capital is a Cave Cats hull", int(foe.faction), CAT)
	approx("an NPC capital has a thin hull", foe.hull_damage_mul, 1.25)
	var npc_dd = v._new_enemy("destroyer", fighter.position + Vector2(0.0, 900.0), _rng())
	for w: Dictionary in npc_dd.weapons:
		eq("an NPC Ravager mounts only guns", String(w["kind"]), "cannon")
	approx("an NPC Ravager closes to gun range", npc_dd.attack_range,
		maxf(float(TacticalScript.ENEMY_STATS["destroyer"][3]), 700.0 * 0.75))
	var npc_cv = v._new_enemy("carrier", fighter.position + Vector2(0.0, -900.0), _rng())
	eq("an NPC Den Ship has no PD curtain", int(npc_cv.pd_bubble_charges), 0)
	# The flights an NPC Den Ship launches are Cave Cats craft with the same traits.
	var npc_wing = v._spawner._new_enemy_wing("FIGHTER", npc_cv, 0, _rng())
	eq("an NPC flight is a Cave Cats flight", int(npc_wing.faction), CAT)
	approx("…with thin hulls", npc_wing.hull_damage_mul, 1.25)
	for w: Dictionary in npc_wing.weapons:
		eq("…and no missiles", String(w["kind"]), "cannon")
	npc_wing.position = fighter.position + Vector2(650.0, 0.0)
	npc_wing.docked = false
	v._tc_combat._engage_target(npc_wing, fighter, DT)
	ok("an NPC Cave Cats craft pounces too", npc_wing.fstate.has(CaveCats.K_POUNCE))
	_unmount(v)


# ── 4. Pounce ───────────────────────────────────────────────────────────────

func _test_pounce() -> void:
	_campaign(CAT, FED)
	var v := _mount()
	var at := Vector2(6000.0, 6000.0)
	var foe = v._new_enemy("cruiser", at + Vector2(700.0, 0.0), _rng())
	ok("the target is a Federation hull", foe.traits == null)

	# The 600 px gate and the commit window.
	var lead = _craft(v, "FIGHTER")
	var craft: Array = _stage_wing(v, lead, at)
	eq("the wing has five craft", craft.size(), 5)
	var speed0: float = lead.speed
	lead.position = foe.position - Vector2(600.0, 0.0)
	h.on_engage(v, lead, foe)
	ok("no pounce from exactly 600 px", lead.fstate.is_empty())
	lead.position = foe.position - Vector2(300.0, 0.0)
	h.on_engage(v, lead, foe)
	ok("no pounce from inside 600 px", lead.fstate.is_empty())
	lead.position = foe.position - Vector2(CaveCats.POUNCE_MAX_RANGE + 50.0, 0.0)
	h.on_engage(v, lead, foe)
	ok("a far craft holds its pounce until the commit window", lead.fstate.is_empty())
	approx("…at its own speed", lead.speed, speed0)

	# A wing pounces together; each craft has its own gate and cooldown.
	_stage_wing(v, lead, at)
	var near = craft[1]
	var far = craft[2]
	var docked = craft[3]
	var tired = craft[4]
	near.position = foe.position - Vector2(590.0, 0.0)
	far.position = foe.position - Vector2(900.0, 0.0)
	docked.docked = true
	tired.fstate[CaveCats.K_POUNCE_CD] = 4.0
	var tracers: int = v._tracers.size()
	var hash0: int = v.compute_state_hash()
	lead.position = foe.position - Vector2(601.0, 0.0)
	h.on_engage(v, lead, foe)
	ok("a pounce starts from just over 600 px", lead.fstate.has(CaveCats.K_POUNCE))
	approx("it lasts 2.5 s", float(lead.fstate[CaveCats.K_POUNCE]), 2.5)
	approx("its cooldown is 12 s", float(lead.fstate[CaveCats.K_POUNCE_CD]), 12.0)
	approx("speed ×1.5", lead.speed, speed0 * 1.5)
	approx("speed_mul is left alone (it means Dive Boost)", lead.speed_mul, 1.0)
	ok("a wingman beyond 600 px joins the leader", far.fstate.has(CaveCats.K_POUNCE))
	ok("a wingman inside 600 px does not", not near.fstate.has(CaveCats.K_POUNCE))
	ok("a docked wingman does not", not docked.fstate.has(CaveCats.K_POUNCE))
	ok("a wingman on cooldown does not", not tired.fstate.has(CaveCats.K_POUNCE))
	approx("…and keeps its speed", tired.speed, speed0)
	eq("each pouncing craft shows a cue", v._tracers.size(), tracers + 4)
	ok("pounce state is desync-checked", v.compute_state_hash() != hash0)

	# Damage ×1.5 for the duration.
	var gun: Dictionary = _cannon_of(lead)
	var key: int = SimRand.mix([7, 8, 9])
	var boosted: float = v._tc_combat._roll_damage(lead, gun, foe, key)
	var plain: float = v._tc_combat._roll_damage(near, _cannon_of(near), foe, key)
	ok("the roll does damage", plain > 0.0)
	approx("damage ×1.5 while pouncing", boosted, plain * 1.5, 0.00001)

	# Engaging again mid-pounce changes nothing.
	h.on_engage(v, lead, foe)
	approx("a pounce does not stack", lead.speed, speed0 * 1.5)
	approx("…or restart", float(lead.fstate[CaveCats.K_POUNCE]), 2.5)

	# 2.5 s later the boost is gone; the cooldown runs on.
	_tick(v, 70)
	ok("still pouncing after 2.3 s", lead.fstate.has(CaveCats.K_POUNCE))
	approx("still fast", lead.speed, speed0 * 1.5)
	_tick(v, 6)
	ok("the pounce ends after 2.5 s", not lead.fstate.has(CaveCats.K_POUNCE))
	approx("the craft has its own speed back", lead.speed, speed0, 0.0001)
	approx("damage is back to normal", v._tc_combat._roll_damage(lead, gun, foe, key), plain, 0.00001)
	approx("the cooldown counts from the start of the pounce",
		float(lead.fstate[CaveCats.K_POUNCE_CD]), 12.0 - 76.0 * DT, 0.01)
	h.on_engage(v, lead, foe)
	ok("no second pounce during the cooldown", not lead.fstate.has(CaveCats.K_POUNCE))
	approx("…and no speed", lead.speed, speed0, 0.0001)
	_tick(v, 280)
	ok("on cooldown after 11.9 s", lead.fstate.has(CaveCats.K_POUNCE_CD))
	_tick(v, 6)
	ok("the cooldown ends after 12 s", lead.fstate.is_empty())
	h.on_engage(v, lead, foe)
	ok("the craft pounces again", lead.fstate.has(CaveCats.K_POUNCE))
	approx("…from its own speed, not the boosted one", lead.speed, speed0 * 1.5, 0.0001)

	# A follower engaging on its own pounces alone.
	_stage_wing(v, lead, foe.position - Vector2(650.0, 0.0))
	h.on_engage(v, far, foe)
	ok("a follower pounces on its own target", far.fstate.has(CaveCats.K_POUNCE))
	ok("…without dragging the wing along", lead.fstate.is_empty())

	# Every small craft pounces; capitals never do.
	for role_v in SMALL:
		var c = _craft(v, String(role_v))
		_stage_wing(v, c, foe.position - Vector2(650.0, 0.0))
		h.on_engage(v, c, foe)
		ok("a %s pounces" % role_v, c.fstate.has(CaveCats.K_POUNCE))
		_stage_wing(v, c, at)
	for role_v in ESCORTS:
		var c = _craft(v, String(role_v))
		c.position = foe.position - Vector2(650.0, 0.0)
		c.docked = false
		h.on_engage(v, c, foe)
		ok("a %s does not pounce" % role_v, c.fstate.is_empty())
		c.position = at

	# Wired into the sim: _engage_target asks, _sim_step counts down.
	var maul = _craft(v, "BOMBER")
	_stage_wing(v, maul, foe.position - Vector2(650.0, 0.0))
	v._tc_combat._engage_target(maul, foe, DT)
	ok("the sim starts a pounce when a craft engages (even on a bombing run)",
		maul.fstate.has(CaveCats.K_POUNCE))
	var fed_wing = v._spawner._new_enemy_wing("FIGHTER", foe, 0, _rng())
	var cat_scout = _craft(v, "SCOUT")
	fed_wing.position = cat_scout.position + Vector2(650.0, 0.0)
	v._tc_combat._engage_target(fed_wing, cat_scout, DT)
	ok("a Federation craft never pounces", fed_wing.fstate.is_empty())
	_stage_wing(v, maul, at)
	maul.fstate[CaveCats.K_POUNCE_CD] = 5.0
	v.sim_step_once()
	approx("the sim runs the cooldown down every step",
		float(maul.fstate.get(CaveCats.K_POUNCE_CD, 0.0)), 5.0 - DT, 0.0001)
	_unmount(v)


# ── 5. Blood scent ──────────────────────────────────────────────────────────

func _test_blood_scent() -> void:
	_campaign(CAT, FED)
	var v := _mount()
	var at := Vector2(6000.0, 6000.0)
	var lead = _craft(v, "FIGHTER")
	var craft: Array = _stage_wing(v, lead, at)
	var other = _craft(v, "HEAVY_FIGHTER")
	_stage_wing(v, other, at + Vector2(0.0, 200.0))
	var foe = v._new_enemy("cruiser", at + Vector2(150.0, 0.0), _rng())
	var gun: Dictionary = _cannon_of(lead)
	var key: int = SimRand.mix([4, 5, 6])
	var plain: float = v._tc_combat._roll_damage(lead, gun, foe, key)
	ok("the roll does damage", plain > 0.0)

	# One kill by one craft is +8 % for every flying craft of the wing.
	craft[4].docked = true
	var prey = v._new_enemy("frigate", at + Vector2(100.0, 0.0), _rng())
	prey.hull = 0.001
	v._tc_combat._apply_damage(craft[1], prey, 5.0)
	ok("the prey died", prey.hull <= 0.0)
	for i in 4:
		eq("craft %d of the wing has the scent" % i,
			int(craft[i].fstate.get(CaveCats.K_SCENT, 0)), 1)
	ok("a docked craft missed it", not craft[4].fstate.has(CaveCats.K_SCENT))
	ok("another wing gets nothing", other.fstate.is_empty())
	approx("one kill is +8 % attack", v._tc_combat._roll_damage(lead, gun, foe, key), plain * 1.08, 0.00001)

	# Five kills cap it at +40 %.
	for n in range(2, 6):
		h.on_kill(v, lead, prey)
		eq("kill %d is banked" % n, int(lead.fstate[CaveCats.K_SCENT]), n)
		approx("kill %d is +%d %%" % [n, n * 8], v._tc_combat._roll_damage(lead, gun, foe, key),
			plain * (1.0 + 0.08 * float(n)), 0.00001)
	for _n in 6:
		h.on_kill(v, lead, prey)
	eq("the scent stops at five kills", int(lead.fstate[CaveCats.K_SCENT]), 5)
	approx("…which is +40 % and no more", v._tc_combat._roll_damage(lead, gun, foe, key),
		plain * 1.40, 0.00001)
	approx("the bonus of a count is capped too", h.scent_bonus(99), 0.40)

	# It stacks with a pounce.
	lead.fstate[CaveCats.K_POUNCE] = 1.0
	approx("pounce and scent multiply", v._tc_combat._roll_damage(lead, gun, foe, key),
		plain * 1.40 * 1.5, 0.00001)
	lead.fstate.erase(CaveCats.K_POUNCE)

	# Docking washes it off — that craft only.
	var hash0: int = v.compute_state_hash()
	approx("docking takes the Federation time",
		v._dock_time(craft[1], 0.5),
		TacticalScript.REARM_TIME + 0.5 * TacticalScript.REPAIR_TIME_SCALE)
	ok("a docked craft loses the scent", not craft[1].fstate.has(CaveCats.K_SCENT))
	eq("its wingmen keep theirs", int(lead.fstate[CaveCats.K_SCENT]), 5)
	ok("blood scent is desync-checked", v.compute_state_hash() != hash0)
	approx("a washed craft is back to plain damage",
		v._tc_combat._roll_damage(craft[1], _cannon_of(craft[1]), foe, key), plain, 0.00001)

	# Only wings pick up a scent.
	var carrier = v._units[v._carrier_id]
	h.on_kill(v, carrier, prey)
	ok("a carrier kill gives nobody the scent", carrier.fstate.is_empty())
	_unmount(v)


# ── 6. Dark-sight ───────────────────────────────────────────────────────────

func _test_dark_sight() -> void:
	_campaign(CAT, FED)
	var v := _mount()
	var at := Vector2(15000.0, 11000.0)   # far from the rest of the fleet
	var watcher = _craft(v, "CRUISER")
	watcher.position = at
	watcher.docked = false
	var ghost = v._new_enemy("frigate", at + Vector2(480.0, 0.0), _rng())
	ghost.cloak_until = v._mission_time + 100.0
	ghost.cloak_decloak_until = 0.0
	v._update_visibility()
	ok("a cloaked unit 480 px away stays cloaked",
		ghost.cloak_decloak_until <= v._mission_time)
	ok("…and unseen", not v._vis_set_for(0).has(ghost.id))
	ghost.position = at + Vector2(440.0, 0.0)
	v._update_visibility()
	ok("inside 450 px it is exposed", ghost.cloak_decloak_until > v._mission_time)
	ok("…but short sensors (400 px) do not reach it yet", not v._vis_set_for(0).has(ghost.id))
	ghost.cloak_decloak_until = 0.0
	ghost.position = at + Vector2(380.0, 0.0)
	v._update_visibility()
	ok("inside sensor range it is exposed and seen",
		ghost.cloak_decloak_until > v._mission_time and v._vis_set_for(0).has(ghost.id))

	# The Federation hull in the same spot sees nothing.
	watcher.cloak_reveal_range = 0.0
	ghost.cloak_decloak_until = 0.0
	ghost.position = at + Vector2(300.0, 0.0)
	var armed: int = v._cloak_revealers
	v._cloak_revealers = 0
	v._update_visibility()
	ok("without dark-sight the same unit stays hidden", not v._vis_set_for(0).has(ghost.id))
	v._cloak_revealers = armed
	_unmount(v)


# ── 7. Weak point defence ───────────────────────────────────────────────────

# Fraction of `n` hostile missiles inside the carrier's PD bubble that one
# projectile step destroys.
func _pd_kill_rate(v: Node, carrier, shooter, n: int) -> float:
	var rack: Dictionary = {"kind": "missile", "damage_mul": 1.0, "bias_capital": 1.0,
		"bias_fighter": 1.0, "hp_x": 0.0, "hp_y": 0.0}
	v._projectiles.clear()
	for _i in n:
		v._spawn_projectile(shooter, rack, carrier, "missile",
			Weapons.MISSILE_SPEED, Weapons.MISSILE_TTL)
	v._advance_projectiles(DT)
	var left: int = v._projectiles.size()
	v._projectiles.clear()
	return float(n - left) / float(n)


func _test_weak_point_defence() -> void:
	approx("a Cave Cats bubble stops ×0.6 as much",
		h.pd_intercept_chance(null, null, {}, 0.5), 0.3)

	_campaign(CAT, FED)
	var v := _mount()
	var carrier = v._units[v._carrier_id]
	var shooter = v._new_enemy("cruiser", carrier.position + Vector2(300.0, 0.0), _rng())
	eq("no PD bubble, no intercepts", _pd_kill_rate(v, carrier, shooter, 100), 0.0)
	carrier.pd_bubble_until = v._mission_time + 100.0
	var fed_pct: float = TacticalScript.PD_BUBBLE_INTERCEPT_PCT
	var cat_rate: float = _pd_kill_rate(v, carrier, shooter, 800)
	approx("a Cave Cats bubble stops 0.6 × the Federation share per tick",
		cat_rate, fed_pct * 0.6, 0.06)
	# The same hull without its package rolls the Federation chance.
	var traits: RefCounted = carrier.traits
	carrier.traits = null
	var fed_rate: float = _pd_kill_rate(v, carrier, shooter, 800)
	carrier.traits = traits
	approx("a Federation bubble stops the Federation share", fed_rate, fed_pct, 0.06)
	ok("the Cave Cats bubble is the weaker one", cat_rate < fed_rate - 0.1)
	_unmount(v)


# ── 8. Rockets ──────────────────────────────────────────────────────────────

func _test_rockets() -> void:
	_campaign(CAT, FED)
	var v := _mount()
	var at := Vector2(6000.0, 6000.0)
	var maul = _craft(v, "BOMBER")
	_stage_wing(v, maul, at)
	maul.facing = 0.0
	var foe = v._new_enemy("cruiser", at + Vector2(250.0, 0.0), _rng())
	foe.velocity = Vector2.ZERO
	var pods: Array = _rockets_of(maul)
	eq("a Maul has four rocket pods", pods.size(), 4)
	eq("a Fang has one", _rockets_of(_craft(v, "HEAVY_FIGHTER")).size(), 1)
	eq("…and two rockets for it", int(_craft(v, "HEAVY_FIGHTER").max_torpedoes), 2)
	var pod: Dictionary = pods[0]
	eq("a pod is torpedo-kind to the sim", String(pod["kind"]), "torpedo")
	approx("a pod reaches 320 px", float(pod["range"]), CaveCats.ROCKET_RANGE)
	eq("a gun still resolves as a gun",
		h.shot_kind(v, maul, _cannon_of(maul), foe, "cannon"), "cannon")

	# One shot: a fast, short-lived, unguided torpedo-kind round.
	v._projectiles.clear()
	var stock: int = maul.torpedoes
	v._fire_weapon(maul, pod, foe)
	eq("a pod launches one round", v._projectiles.size(), 1)
	eq("…from the rocket pool", maul.torpedoes, stock - 1)
	approx("…and reloads", float(pod["cd"]), CaveCats.ROCKET_CD)
	var p: Dictionary = v._projectiles[0]
	eq("the round is torpedo-kind", String(p["kind"]), "torpedo")
	approx("it is fast", float(p["speed"]), CaveCats.ROCKET_SPEED)
	ok("…faster than a torpedo", float(p["speed"]) > Weapons.TORPEDO_SPEED)
	approx("it is short-lived", float(p["ttl"]), CaveCats.ROCKET_TTL)
	approx("it does not home", float(p["homing_turn"]), 0.0)
	approx("it carries the pod's damage", float(p["damage_mul"]), CaveCats.ROCKET_DAMAGE_MUL)

	# Unguided: the target steps aside, the rocket flies on and burns out.
	var vel0: Vector2 = p["vel"]
	foe.position = at + Vector2(250.0, 2500.0)
	for _i in 12:
		v._advance_projectiles(DT)
	eq("the rocket is still flying", v._projectiles.size(), 1)
	ok("…dead straight", (v._projectiles[0]["vel"] as Vector2).is_equal_approx(vel0))
	approx("…down the launch bearing",
		(v._projectiles[0]["pos"] as Vector2).y, v._hardpoint_world(maul, pod).y, 8.0)
	for _i in 32:
		v._advance_projectiles(DT)
	eq("it burns out after 1.4 s", v._projectiles.size(), 0)
	approx("a rocket that misses does no damage", foe.hull, 1.0, 0.0001)

	# A Federation torpedo at the same target does turn.
	var fed_tube: Dictionary = {"kind": "torpedo", "damage_mul": 1.0, "hp_x": 0.0, "hp_y": 0.0}
	foe.position = at + Vector2(250.0, 0.0)
	v._spawn_projectile(maul, fed_tube, foe, "torpedo", Weapons.TORPEDO_SPEED, Weapons.TORPEDO_TTL)
	var fed_vel0: Vector2 = v._projectiles[0]["vel"]
	foe.position = at + Vector2(250.0, 2500.0)
	for _i in 12:
		v._advance_projectiles(DT)
	ok("(a guided torpedo follows the target)",
		not (v._projectiles[0]["vel"] as Vector2).is_equal_approx(fed_vel0))
	v._projectiles.clear()

	# A salvo at a target that holds still lands.
	foe.position = at + Vector2(250.0, 0.0)
	foe.hull = 1.0
	for w: Dictionary in pods:
		v._fire_weapon(maul, w, foe)
	eq("four pods, four rockets", v._projectiles.size(), 4)
	for _i in 40:
		v._advance_projectiles(DT)
	ok("rockets hurt a capital that holds still", foe.hull < 1.0)
	eq("…and are spent", v._projectiles.size(), 0)

	# A rocket launched mid-pounce carries the bonus with it, once.
	maul.fstate[CaveCats.K_POUNCE] = 1.0
	v._fire_weapon(maul, pod, foe)
	approx("a pounce rocket is launched at ×1.5",
		float(v._projectiles[0]["damage_mul"]), CaveCats.ROCKET_DAMAGE_MUL * 1.5)
	approx("the pod itself is unchanged", float(pod["damage_mul"]), CaveCats.ROCKET_DAMAGE_MUL)
	approx("…and is not boosted again on impact",
		h.outgoing_damage(v, maul, {"kind": "torpedo"}, foe, 1.0), 1.0)
	approx("(a gun is boosted when it fires)",
		h.outgoing_damage(v, maul, {"kind": "cannon"}, foe, 1.0), 1.5)
	maul.fstate.clear()
	v._projectiles.clear()

	# Rockets only go for capitals, like the torpedoes they replace.
	var fed_wing = v._spawner._new_enemy_wing("FIGHTER", foe, 0, _rng())
	fed_wing.position = at + Vector2(200.0, 0.0)
	fed_wing.docked = false
	foe.position = at + Vector2(0.0, 5000.0)
	v._update_visibility()
	pod["cd"] = 0.0
	var tgt = v._find_target_for_weapon(maul, pod)
	ok("a rocket pod does not pick a fighter", tgt == null or v._is_capital(tgt))
	_unmount(v)


# ── 9. Engagement postures ──────────────────────────────────────────────────

func _test_postures() -> void:
	var table: Dictionary = TacticalScript.ENGAGE_PROFILE
	_campaign(CAT, FED)
	var v := _mount()
	var at := Vector2(6000.0, 6000.0)
	var foe = v._new_enemy("cruiser", at + Vector2(700.0, 0.0), _rng())
	foe.velocity = Vector2.ZERO

	var whisker = _craft(v, "SCOUT")
	var ravager = _craft(v, "DESTROYER")
	var pride = _craft(v, "CRUISER")
	var claw = _craft(v, "FIGHTER")
	var prowler = _craft(v, "FRIGATE")
	eq("a Whisker flies pursuit, not the scout stand-off",
		h.engage_profile(v, whisker, foe, table["SCOUT"]), {})
	eq("a Ravager flies pursuit, not the torpedo lane",
		h.engage_profile(v, ravager, foe, table["DESTROYER"]), {})
	var ring: Dictionary = h.engage_profile(v, pride, foe, table["CRUISER"])
	eq("a Pride Ship holds a ring", String(ring.get("kind", "")), "kite")
	var broadside: float = 0.0
	for w: Dictionary in pride.weapons:
		if absf(absf(float(w["arc_center"])) - PI / 2.0) < 0.01:
			broadside = maxf(broadside, float(w["range"]))
	approx("its broadside reaches 660 px", broadside, 880.0 * 0.75)
	approx("…and the ring sits just inside it", float(ring["kite_range"]),
		broadside * CaveCats.PRIDE_SHIP_RING_FRAC)
	ok("it turns beam-on before it leaves gun range",
		float(ring["kite_range"]) * 1.1 < broadside)
	approx("it breaks away when the target gets too close", float(ring["break_dist"]),
		broadside * CaveCats.PRIDE_SHIP_BREAK_FRAC)
	# A shorter gun (an armory variant) pulls the ring in with it.
	var stock: Array = pride.weapons
	var short: Array = []
	for w: Dictionary in stock:
		var copy: Dictionary = w.duplicate()
		copy["range"] = float(w["range"]) * 0.5
		short.append(copy)
	pride.weapons = short
	approx("a shorter broadside means a tighter ring",
		float(h.engage_profile(v, pride, foe, table["CRUISER"])["kite_range"]),
		broadside * 0.5 * CaveCats.PRIDE_SHIP_RING_FRAC)
	pride.weapons = []
	eq("a Pride Ship with no beam gun keeps the posture of its role",
		h.engage_profile(v, pride, foe, table["CRUISER"]), table["CRUISER"])
	pride.weapons = stock
	var keep: Dictionary = {"kind": "kite", "kite_range": 1.0}
	eq("a Claw keeps the posture of its role", h.engage_profile(v, claw, foe, keep), keep)
	eq("a Prowler keeps the posture of its role", h.engage_profile(v, prowler, foe, keep), keep)

	# Wired: at 700 px a Federation scout would back off to its 850 px ring; a
	# Whisker closes.
	_stage_wing(v, whisker, at)
	whisker.facing = 0.0
	for _i in 30:
		v._tc_combat._engage_target(whisker, foe, DT)
		h.on_tick(v, DT)
	ok("a Whisker closes on its target",
		whisker.position.distance_to(foe.position) < 560.0)
	# …and a Pride Ship, inside the Federation cruiser's 836 px ring, closes too.
	pride.position = at
	pride.velocity = Vector2.ZERO
	pride.facing = 0.0
	pride.docked = false
	for _i in 120:
		v._tc_combat._engage_target(pride, foe, DT)
	ok("a Pride Ship closes to its own ring",
		pride.position.distance_to(foe.position) < 690.0)
	_unmount(v)


# ── 10. Placeholders ────────────────────────────────────────────────────────

func _shape_of(rec: Recorder) -> String:
	var parts: Array = []
	for pl: Array in rec.polylines:
		for pt: Vector2 in pl[0]:
			parts.append("%d,%d" % [roundi(pt.x * 10.0), roundi(pt.y * 10.0)])
		parts.append("|")
	for ln: Array in rec.lines:
		parts.append("%s>%s" % [ln[0], ln[1]])
	return " ".join(parts)


func _test_placeholders() -> void:
	var col := Color(0.2, 0.9, 0.4)
	var shapes: Dictionary = {}
	var reach: Dictionary = {}
	for slug_v in SLUGS:
		var slug: String = String(slug_v)
		var rec := Recorder.new()
		var pos := Vector2(300.0, 200.0)
		ok("%s draws a placeholder" % slug, h.draw_placeholder(rec, slug, pos, 0.0, col, 1))
		ok("%s is an outline" % slug, rec.polylines.size() >= 1)
		ok("%s stays simple" % slug, rec.polylines.size() + rec.lines.size() <= 3)
		var r := 0.0
		for pl: Array in rec.polylines:
			var pts: PackedVector2Array = pl[0]
			ok("%s outline is closed" % slug, pts[0].is_equal_approx(pts[pts.size() - 1]))
			eq("%s uses the colour it is given" % slug, pl[1], col)
			for pt: Vector2 in pts:
				r = maxf(r, pt.distance_to(pos))
		for ln: Array in rec.lines:
			eq("%s mark uses the colour it is given" % slug, ln[2], col)
		reach[slug] = r
		shapes[_shape_of(rec)] = true

		# The silhouette turns with the hull.
		var turned := Recorder.new()
		h.draw_placeholder(turned, slug, pos, PI / 2.0, col, 1)
		var a: PackedVector2Array = rec.polylines[0][0]
		var b: PackedVector2Array = turned.polylines[0][0]
		var same := a.size() == b.size()
		for i in mini(a.size(), b.size()):
			if not (pos + (a[i] - pos).rotated(PI / 2.0)).is_equal_approx(b[i]):
				same = false
		ok("%s turns with its facing" % slug, same)
	eq("every hull has its own silhouette", shapes.size(), SLUGS.size())
	ok("small craft are small", float(reach["fighter"]) < 12.0)
	ok("a capital is bigger than a fighter", float(reach["frigate"]) > float(reach["bomber"]))
	ok("the Pride Ship is bigger than the Prowler",
		float(reach["cruiser"]) > float(reach["frigate"]))
	ok("the Den Ship is the biggest hull", float(reach["carrier"]) > float(reach["cruiser"]))
	ok("carrier classes scale",
		float(reach["carrier_escort"]) < float(reach["carrier"])
		and float(reach["carrier"]) < float(reach["carrier_super"]))
	# The Den Ship's nose points along its facing (prongs forward).
	var nose := Recorder.new()
	h.draw_placeholder(nose, "carrier", Vector2.ZERO, 0.0, col, 1)
	var fwd_max := 0.0
	var aft_max := 0.0
	for pt: Vector2 in nose.polylines[0][0]:
		fwd_max = maxf(fwd_max, pt.x)
		aft_max = maxf(aft_max, -pt.x)
	ok("the prongs rake forward", fwd_max > aft_max)

	for slug_v in ["transport", "station", "shuttle", "gunship", "recon"]:
		var rec := Recorder.new()
		ok("%s is left to the Federation blip" % slug_v,
			not h.draw_placeholder(rec, String(slug_v), Vector2.ZERO, 0.0, col, 1))
		eq("…and nothing is drawn for it", rec.polylines.size() + rec.lines.size(), 0)
	# Every hull the sim can ask for maps to a slug the package draws.
	for unit_v in SMALL + ESCORTS + NPC_HULLS:
		ok("unit type %s has a silhouette" % unit_v,
			SLUGS.has(ShipVisuals.role_slug(String(unit_v), 1)))
	for cls in 3:
		ok("carrier class %d has a silhouette" % cls,
			SLUGS.has(ShipVisuals.role_slug("CARRIER", cls)))


# ── 11. Determinism ─────────────────────────────────────────────────────────

const DET_TICKS: int = 300
const DET_CHECKPOINTS: Array = [1, 60, 150, 240, 300]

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


# Fly the local fleet into a melee in the busiest enemy sector. Records the
# state hash at each checkpoint and how much each trait was used.
func _run_brawl(player_faction: int, enemy_faction: int) -> Dictionary:
	_campaign(player_faction, enemy_faction, player_faction == CAT)
	var sector: int = _busiest_sector()
	GameManager.current_sector_idx = sector
	WarStateManager.set_current_sector(sector)
	var v := _mount()
	var out: Dictionary = {"hashes": [], "units": v._units.size(), "cats": 0,
		"pounces": 0, "scents": 0, "rockets": 0, "dead": 0}
	for u in v._units.values():
		if int(u.faction) == CAT:
			out["cats"] = int(out["cats"]) + 1
	var pounced: Dictionary = {}
	var rockets: Dictionary = {}
	for t in range(1, DET_TICKS + 1):
		if t == 2:
			# Drop every team-0 unit a pounce away from the team-1 centroid.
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
			var n := 0
			for id: int in ids:
				if v._units[id].team == 0:
					v._units[id].position = centre + Vector2(
						700.0 + 12.0 * float(k % 9), 14.0 * float(k / 9))
					k += 1
				else:
					# Every third enemy is nearly dead, so the fight has kills.
					if n % 3 == 0:
						v._units[id].hull = 0.04
					n += 1
		if t == 3:
			for i in 40:
				v.apply_command_external(CommandDataScript.launch_wing(i))
		if t == 6:
			for i in 40:
				v.apply_command_external(CommandDataScript.set_order(i, 1))   # ATTACK
		v.sim_step_once()
		for u in v._units.values():
			if u.fstate.has(CaveCats.K_POUNCE):
				pounced[u.id] = true
		for p: Dictionary in v._projectiles:
			if is_equal_approx(float(p["speed"]), CaveCats.ROCKET_SPEED):
				rockets[int(p["pid"])] = true
		if DET_CHECKPOINTS.has(t):
			(out["hashes"] as Array).append(v.compute_state_hash())
	for u in v._units.values():
		if u.hull <= 0.0:
			out["dead"] = int(out["dead"]) + 1
		if u.fstate.has(CaveCats.K_SCENT):
			out["scents"] = int(out["scents"]) + 1
	out["pounces"] = pounced.size()
	out["rockets"] = rockets.size()
	_unmount(v)
	return out


func _test_determinism() -> void:
	# Cave Cats on both sides.
	var a: Dictionary = _run_brawl(CAT, CAT)
	eq("every unit of a Cave Cats mirror is a Cave Cats hull", int(a["cats"]), int(a["units"]))
	ok("the mirror has units", int(a["units"]) > 20)
	ok("craft pounced in the mirror", int(a["pounces"]) > 0)
	ok("rockets flew in the mirror", int(a["rockets"]) > 0)
	ok("ships died in the mirror", int(a["dead"]) > 0)
	ok("wings picked up a blood scent in the mirror", int(a["scents"]) > 0)
	ok("the hash moves with the sim", a["hashes"][0] != a["hashes"][DET_CHECKPOINTS.size() - 1])
	var b: Dictionary = _run_brawl(CAT, CAT)
	eq("a Cave Cats mirror replays to the same hashes", b["hashes"], a["hashes"])
	eq("…with the same pounces", int(b["pounces"]), int(a["pounces"]))
	eq("…and the same rockets", int(b["rockets"]), int(a["rockets"]))
	eq("…and the same blood scent", int(b["scents"]), int(a["scents"]))
	eq("…and the same losses", int(b["dead"]), int(a["dead"]))

	# Cave Cats against the Federation.
	var c: Dictionary = _run_brawl(CAT, FED)
	ok("the mixed game has both factions",
		int(c["cats"]) > 0 and int(c["cats"]) < int(c["units"]))
	ok("ships died in the mixed game", int(c["dead"]) > 0)
	ok("craft pounced in the mixed game", int(c["pounces"]) > 0)
	ok("wings picked up a blood scent in the mixed game", int(c["scents"]) > 0)
	var d: Dictionary = _run_brawl(CAT, FED)
	eq("a mixed game replays to the same hashes", d["hashes"], c["hashes"])
	ok("the enemy's faction changes the game", c["hashes"] != a["hashes"])

	# The Federation attacking a Cave Cats side: NPC traits replay too.
	var e: Dictionary = _run_brawl(FED, CAT)
	var f: Dictionary = _run_brawl(FED, CAT)
	ok("a Cave Cats enemy fields Cave Cats hulls", int(e["cats"]) > 0)
	eq("a Federation vs Cave Cats game replays to the same hashes", f["hashes"], e["hashes"])
