extends "res://tests/TestBase.gd"

# =============================================================================
#  TestUnitFactory — characterisation of scripts/sim/UnitFactory.gd.
#
#  Written for RefactorPlan Phase 4 step 6, BEFORE the extraction, because the
#  19 functions it covers had no direct coverage at all: TestWeapons and
#  TestOrdnance assert the shape of the DATA TABLES, and the faction suites
#  assert FactionHulls' scaling — nobody asserted that the spawn path actually
#  reads either of them. The golden determinism fixture would catch a change
#  that reaches a simulated tick; this catches one that does not (a perk flag
#  nothing has exercised yet, a variant multiplier on an unflown airframe) and,
#  unlike the fixture, it says WHICH function moved.
#
#  Style, deliberately: nothing below pins a hand-typed number out of a table.
#  Every expectation is derived from the live table the function is supposed to
#  read (Weapons.*, FactionHulls.*), so this suite cannot drift the way the old
#  mirror suites did — it fails only when the WIRING between table and TUnit
#  breaks. The hand-typed values that do appear (1.25, 1.30, 0.15 …) are the
#  mod / perk multipliers, which live in no table at all — they are literals in
#  the function bodies, and pinning them here is the whole point.
#
#  Determinism: _test_tier_roll_draw_count and _test_enemy_perk_draw_order
#  assert the NUMBER AND ORDER of draws taken off the caller's RNG, not just
#  the outcome. Those two functions are threaded through the enemy-hangar spawn
#  loop on one shared RNG, so an added or skipped draw shifts every later
#  spawn in the sector — a desync the outcome alone would not reveal.
# =============================================================================

const TV = preload("res://scripts/ui/TacticalView.gd")
const TacticalScene = preload("res://scenes/TacticalView.tscn")
const UnitFactory = preload("res://scripts/sim/UnitFactory.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")
const Factions = preload("res://scripts/data/Factions.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")

const SEED: int = 0x5EED_7EA7
const SECTORS: int = 18

# Every airframe the factory builds a wing for, and every NPC hull it builds a
# capital for. Read off the live tables so a new row joins the sweep for free.
var _wing_keys: Array = []
var _npc_keys: Array = []


func _init() -> void:
	super("UnitFactory")


func run() -> void:
	_wing_keys = TV.WING_STATS.keys()
	_npc_keys = TV.ENEMY_STATS.keys()

	GameManager.new_campaign(SECTORS, SEED)

	# Table-only tests need no scene.
	_test_tables_are_one_definition()
	_test_wing_stats_per_faction()
	_test_npc_stats_per_faction()
	_test_weapon_counts_per_airframe_per_faction()
	_test_weapon_slot_values_match_the_table()
	_test_weapons_are_per_unit_copies()
	_test_max_weapon_range()
	_test_reset_weapon_cooldowns()
	_test_variant_overlay()
	_test_variant_fallbacks()
	_test_wing_mods()
	_test_wing_perks()
	_test_capital_perks()
	_test_ability_charges()
	_test_tier_roll_draw_count()
	_test_enemy_perk_draw_order()
	_test_enemy_perk_gate()

	# The view-side halves that stayed on TacticalView.
	var v := _mount()
	_test_stamp_and_faction_spawned(v)
	_test_hull_label_per_faction(v)
	_test_populate_weapons_matches_the_factory(v)
	_test_carrier_keys_off_control_not_team(v)
	_unmount(v)

	GameManager.new_campaign(SECTORS, SEED)


# ---------------------------------------------------------------------------
# Harness — same shape as TestWeapons.
# ---------------------------------------------------------------------------

func _mount() -> Node:
	var view: Node = TacticalScene.instantiate()
	view.set_process(false)
	(Engine.get_main_loop() as SceneTree).root.add_child(view)
	return view


func _unmount(view: Node) -> void:
	(Engine.get_main_loop() as SceneTree).root.remove_child(view)
	view.free()


# A bare TUnit: no roster index, so _wing_data_for returns null and the stock
# (variant-free) path is what runs.
func _unit(type_key: String, faction: int = 0, team: int = 0, is_wing: bool = true):
	var u = TV.TUnit.new()
	u.id = 1
	u.team = team
	u.is_wing = is_wing
	u.unit_type = type_key
	u.hull = 1.0
	u.roster_idx = -1
	u.faction = faction
	u.traits = FactionHulls.traits(faction)
	return u


func _wing_data(perks: Array = [], mods: Array = [], captain: bool = false) -> WingData:
	var wd := WingData.new()
	wd.mods = mods
	if not perks.is_empty() or captain:
		var p := PilotData.new()
		p.perks = perks
		p.is_captain = captain
		wd.pilot = p
	return wd


# ---------------------------------------------------------------------------
# Stat tables — ONE definition, aliased by TacticalView.
# ---------------------------------------------------------------------------

func _test_tables_are_one_definition() -> void:
	ok("TacticalView.ENEMY_STATS is UnitFactory's table",
		TV.ENEMY_STATS == UnitFactory.ENEMY_STATS)
	ok("TacticalView.WING_STATS is UnitFactory's table",
		TV.WING_STATS == UnitFactory.WING_STATS)
	# Shape, so a reordered column is caught here and not 500 ticks later.
	for key_v in UnitFactory.ENEMY_STATS.keys():
		eq("ENEMY_STATS[%s] has 8 columns" % String(key_v),
			(UnitFactory.ENEMY_STATS[key_v] as Array).size(), 8)
	for key_v in UnitFactory.WING_STATS.keys():
		eq("WING_STATS[%s] has 7 columns" % String(key_v),
			(UnitFactory.WING_STATS[key_v] as Array).size(), 7)


# wing_stats / npc_stats are pure routing: the Federation line in, the
# faction-scaled line out. Assert they route, for every faction and every row.
func _test_wing_stats_per_faction() -> void:
	for f in Factions.COUNT:
		for key_v in _wing_keys:
			var key: String = String(key_v)
			var want: Array = FactionHulls.wing_stats(f, key, TV.WING_STATS[key])
			eq("wing_stats(%s, faction %d)" % [key, f],
				UnitFactory.wing_stats(key, f), want)
	# An unknown airframe falls back to the FIGHTER line, not to an empty one.
	eq("an unknown wing key falls back to FIGHTER",
		UnitFactory.wing_stats("NOT_A_WING", 0),
		FactionHulls.wing_stats(0, "NOT_A_WING", TV.WING_STATS["FIGHTER"]))


func _test_npc_stats_per_faction() -> void:
	for f in Factions.COUNT:
		for key_v in _npc_keys:
			var key: String = String(key_v)
			var want: Array = FactionHulls.npc_stats(f, key, TV.ENEMY_STATS[key])
			eq("npc_stats(%s, faction %d)" % [key, f],
				UnitFactory.npc_stats(key, f), want)
	# The fallback hull is a parameter, and both spellings are live call sites.
	eq("an unknown hull falls back to the default frigate line",
		UnitFactory.npc_stats("NOT_A_HULL", 0),
		FactionHulls.npc_stats(0, "NOT_A_HULL", TV.ENEMY_STATS["frigate"]))
	eq("…or to the caller's fallback",
		UnitFactory.npc_stats("NOT_A_HULL", 0, "cruiser"),
		FactionHulls.npc_stats(0, "NOT_A_HULL", TV.ENEMY_STATS["cruiser"]))


# ---------------------------------------------------------------------------
# Weapons — counts and per-slot values, every airframe x every faction.
# ---------------------------------------------------------------------------

func _test_weapon_counts_per_airframe_per_faction() -> void:
	var keys: Array = _wing_keys + _npc_keys + ["PLAYER_CARRIER"]
	for f in Factions.COUNT:
		for key_v in keys:
			var key: String = String(key_v)
			var built: Array = UnitFactory.make_weapons_for(key, f)
			eq("%s / faction %d mounts every hardpoint" % [key, f],
				built.size(), FactionHulls.weapons(f, key).size())
	# The one airframe that is SUPPOSED to be unarmed stays unarmed.
	ok("the Shuttle carries no hardpoints",
		UnitFactory.make_weapons_for("SHUTTLE", 0).is_empty())


func _test_weapon_slot_values_match_the_table() -> void:
	for f in Factions.COUNT:
		for key_v in _wing_keys:
			var key: String = String(key_v)
			var src: Array = FactionHulls.weapons(f, key)
			var built: Array = UnitFactory.make_weapons_for(key, f)
			for i in built.size():
				var w: Dictionary = built[i]
				var s: Dictionary = src[i]
				var tag := "%s/f%d slot %d" % [key, f, i]
				approx("%s range" % tag,
					float(w.get("range", -1.0)), float(s.get("range", -1.0)))
				approx("%s cd_max" % tag,
					float(w.get("cd_max", -1.0)), float(s.get("cd_max", -1.0)))
				eq("%s ordnance" % tag,
					String(w.get("ordnance", "")), String(s.get("ordnance", "")))
				approx("%s arc_half" % tag,
					float(w.get("arc_half", -1.0)), float(s.get("arc_half", -1.0)))
				approx("%s starts off cooldown" % tag, float(w["cd"]), 0.0)
				eq("%s keeps its kind" % tag,
					String(w.get("kind", "")), String(s.get("kind", "")))
				# The six defaults _make_weapons_for fills in when the table
				# row omits them. A missing one divides by nothing and silently
				# zeroes a hardpoint's damage downstream.
				for field: String in ["damage_mul", "bias_capital", "bias_fighter",
						"torpedo_turn_mul"]:
					approx("%s %s defaults to 1" % [tag, field],
						float(w[field]), float(s.get(field, 1.0)))
				for field: String in ["hp_x", "hp_y"]:
					approx("%s %s defaults to 0" % [tag, field],
						float(w[field]), float(s.get(field, 0.0)))


# Each unit owns its weapons: cooldowns and variant overlays are per-TUnit
# state, so a shared row would couple two craft's rates of fire.
func _test_weapons_are_per_unit_copies() -> void:
	var a: Array = UnitFactory.make_weapons_for("FIGHTER", 0)
	var b: Array = UnitFactory.make_weapons_for("FIGHTER", 0)
	ok("two fighters get the same hardpoint count", a.size() == b.size())
	ok("the fighter has hardpoints at all", not a.is_empty())
	(a[0] as Dictionary)["cd"] = 9.0
	approx("one fighter's cooldown does not reach the other",
		float((b[0] as Dictionary)["cd"]), 0.0)
	approx("…nor the table row",
		float((Weapons.WEAPONS_TABLE["FIGHTER"][0] as Dictionary).get("cd", 0.0)), 0.0)


func _test_max_weapon_range() -> void:
	var u = _unit("FIGHTER")
	u.weapons = []
	approx("no hardpoints → 0 range", UnitFactory.max_weapon_range(u), 0.0)
	u.weapons = [{"range": 120.0}, {"range": 480.0}, {"range": 300.0}]
	approx("the LONGEST gun, not the average or the first",
		UnitFactory.max_weapon_range(u), 480.0)
	u.weapons = [{}]
	approx("a row with no range reads 0", UnitFactory.max_weapon_range(u), 0.0)


func _test_reset_weapon_cooldowns() -> void:
	var u = _unit("HEAVY_FIGHTER")
	u.weapons = UnitFactory.make_weapons_for("HEAVY_FIGHTER", 0)
	for w_v in u.weapons:
		(w_v as Dictionary)["cd"] = 3.0
	UnitFactory.reset_weapon_cooldowns(u)
	var hot := 0
	for w_v in u.weapons:
		if float((w_v as Dictionary)["cd"]) != 0.0:
			hot += 1
	eq("relaunch clears every cooldown", hot, 0)


# ---------------------------------------------------------------------------
# Armory variants — the multiplicative overlay on each hardpoint.
# ---------------------------------------------------------------------------

func _test_variant_overlay() -> void:
	# Drive a real slot class through a real non-stock variant and check each
	# multiplier lands on the field it names.
	var slots: Array = FactionHulls.slot_classes(0, "FIGHTER")
	ok("the Fighter declares slot classes", not slots.is_empty())
	var slot_class: String = String(slots[0])
	var variants: Array = Weapons.WEAPON_VARIANTS.get(slot_class, [])
	ok("%s has variants" % slot_class, variants.size() > 1)
	var pick: Dictionary = variants[1]

	var base: Array = UnitFactory.make_weapons_for("FIGHTER", 0)
	var u = _unit("FIGHTER")
	u.weapons = UnitFactory.make_weapons_for("FIGHTER", 0)
	var wd := _wing_data()
	wd.weapon_choices = [String(pick["id"])]
	UnitFactory.apply_weapon_variants(u, wd)

	var w: Dictionary = u.weapons[0]
	var b: Dictionary = base[0]
	approx("range scales by range_mul",
		float(w.get("range", 0.0)), float(b.get("range", 0.0)) * float(pick.get("range_mul", 1.0)))
	approx("cd_max scales by cd_mul",
		float(w.get("cd_max", 0.0)), float(b.get("cd_max", 0.0)) * float(pick.get("cd_mul", 1.0)))
	approx("damage_mul scales by damage_mul",
		float(w["damage_mul"]), float(b["damage_mul"]) * float(pick.get("damage_mul", 1.0)))
	approx("bias_capital scales by bias_capital_mul",
		float(w["bias_capital"]),
		float(b["bias_capital"]) * float(pick.get("bias_capital_mul", 1.0)))
	approx("bias_fighter scales by bias_fighter_mul",
		float(w["bias_fighter"]),
		float(b["bias_fighter"]) * float(pick.get("bias_fighter_mul", 1.0)))
	eq("the slot records the variant it mounts",
		String(w["variant_id"]), String(pick["id"]))
	eq("…and its class", String(w["slot_class"]), slot_class)
	# Untouched slots keep the stock numbers.
	if u.weapons.size() > 1:
		approx("an unchosen slot is left at stock range",
			float((u.weapons[1] as Dictionary)["range"]), float((base[1] as Dictionary)["range"]))


func _test_variant_fallbacks() -> void:
	var variants: Array = Weapons.WEAPON_VARIANTS["L_CANNON"]
	eq("an empty choice resolves to the stock variant (index 0)",
		UnitFactory.find_variant(variants, ""), variants[0])
	eq("an id that no longer exists resolves to stock too",
		UnitFactory.find_variant(variants, "DELETED_IN_A_PATCH"), variants[0])
	eq("a real id resolves to itself",
		UnitFactory.find_variant(variants, String((variants[1] as Dictionary)["id"])),
		variants[1])
	# A hull with no declared slot classes takes the early-out and is untouched.
	var u = _unit("SHUTTLE")
	u.weapons = [{"range": 100.0, "cd_max": 1.0, "damage_mul": 1.0,
		"bias_capital": 1.0, "bias_fighter": 1.0}]
	var wd := _wing_data()
	wd.weapon_choices = ["GATLING"]
	UnitFactory.apply_weapon_variants(u, wd)
	approx("a hull with no slot classes is left alone",
		float((u.weapons[0] as Dictionary)["range"]), 100.0)
	ok("…and records no variant", not (u.weapons[0] as Dictionary).has("variant_id"))


# ---------------------------------------------------------------------------
# Frame mods — the literals live in the function, so they are pinned here.
# ---------------------------------------------------------------------------

func _test_wing_mods() -> void:
	var u = _unit("FIGHTER")
	u.defense = 1.0; u.speed = 100.0
	UnitFactory.apply_wing_mods(u, _wing_data([], ["ARMOR_PLATING"]))
	approx("ARMOR_PLATING +25% defense", u.defense, 1.25)
	approx("ARMOR_PLATING -10% speed", u.speed, 90.0)

	u = _unit("FIGHTER")
	u.turn_rate = 2.0; u.detect_range = 500.0
	UnitFactory.apply_wing_mods(u, _wing_data([], ["AVIONICS"]))
	approx("AVIONICS +20% turn rate", u.turn_rate, 2.4)
	approx("AVIONICS +15% sensors", u.detect_range, 575.0)

	u = _unit("BOMBER")
	u.max_missiles = 10; u.max_ammo = 100; u.max_torpedoes = 3
	u.missiles = 0; u.ammo = 0; u.torpedoes = 0
	UnitFactory.apply_wing_mods(u, _wing_data([], ["AMMO_STORE"]))
	eq("AMMO_STORE +30% missile rack", u.max_missiles, 13)
	eq("AMMO_STORE +30% ammo", u.max_ammo, 130)
	eq("AMMO_STORE +30% tubes", u.max_torpedoes, 4)
	eq("…and tops the magazines off", u.missiles, u.max_missiles)
	eq("…ammo too", u.ammo, u.max_ammo)
	eq("…torpedoes too", u.torpedoes, u.max_torpedoes)

	u = _unit("FIGHTER")
	u.weapons = [{"cd_max": 2.0, "bias_fighter": 1.0}]
	UnitFactory.apply_wing_mods(u, _wing_data([], ["AUTOLOADER"]))
	approx("AUTOLOADER -25% cycle time",
		float((u.weapons[0] as Dictionary)["cd_max"]), 1.5)

	u = _unit("FIGHTER")
	u.weapons = [{"cd_max": 2.0, "bias_fighter": 1.0}]
	UnitFactory.apply_wing_mods(u, _wing_data([], ["TARGETING_AI"]))
	approx("TARGETING_AI +20% anti-fighter bias",
		float((u.weapons[0] as Dictionary)["bias_fighter"]), 1.2)

	u = _unit("FIGHTER")
	u.defense = 1.0
	UnitFactory.apply_wing_mods(u, _wing_data([], ["ECM_SUITE"]))
	approx("ECM_SUITE +15% defense", u.defense, 1.15)

	u = _unit("FIGHTER")
	u.speed = 100.0; u.defense = 1.0
	UnitFactory.apply_wing_mods(u, _wing_data([], ["THRUSTERS"]))
	approx("THRUSTERS +20% speed", u.speed, 120.0)
	approx("THRUSTERS -10% defense", u.defense, 0.9)

	# Two mods stack multiplicatively, in slot order.
	u = _unit("FIGHTER")
	u.speed = 100.0; u.defense = 1.0
	UnitFactory.apply_wing_mods(u, _wing_data([], ["ARMOR_PLATING", "THRUSTERS"]))
	approx("stacked speed", u.speed, 100.0 * 0.90 * 1.20)
	approx("stacked defense", u.defense, 1.0 * 1.25 * 0.90)

	# An unknown id is ignored rather than throwing.
	u = _unit("FIGHTER")
	u.speed = 100.0
	UnitFactory.apply_wing_mods(u, _wing_data([], ["NOT_A_MOD"]))
	approx("an unknown mod changes nothing", u.speed, 100.0)


# ---------------------------------------------------------------------------
# Pilot perks — the booleans combat branches on.
# ---------------------------------------------------------------------------

func _test_wing_perks() -> void:
	var u = _unit("FIGHTER")
	UnitFactory.apply_wing_perks(u, _wing_data(["ACE_PILOT"]))
	ok("ACE_PILOT sets its flag", u.perk_ace_pilot)

	u = _unit("FIGHTER")
	UnitFactory.apply_wing_perks(u, _wing_data(["DEAD_EYE"]))
	ok("DEAD_EYE sets its flag", u.perk_dead_eye)

	u = _unit("FIGHTER")
	u.turn_rate = 2.0
	UnitFactory.apply_wing_perks(u, _wing_data(["TURN_FIGHTER"]))
	ok("TURN_FIGHTER sets its flag", u.perk_turn_fighter)
	approx("…and turns 25% faster", u.turn_rate, 2.5)

	u = _unit("FIGHTER")
	UnitFactory.apply_wing_perks(u, _wing_data(["HUNTER"]))
	ok("HUNTER sets its flag", u.perk_hunter)

	u = _unit("FIGHTER")
	UnitFactory.apply_wing_perks(u, _wing_data(["IRON_GUT"]))
	ok("IRON_GUT sets its flag", u.perk_iron_gut)

	u = _unit("FIGHTER")
	u.cannon_hit_bonus = 0.0
	UnitFactory.apply_wing_perks(u, _wing_data(["VETERAN"]))
	ok("VETERAN sets its flag", u.perk_veteran)
	approx("…and adds 0.15 cannon accuracy", u.cannon_hit_bonus, 0.15)

	# A pilotless wing is a no-op, not a crash — most NPC wings have no pilot.
	u = _unit("FIGHTER")
	u.turn_rate = 2.0
	UnitFactory.apply_wing_perks(u, _wing_data())
	ok("a wing with no pilot takes no perks", not u.perk_ace_pilot)
	approx("…and no stat tweaks", u.turn_rate, 2.0)

	# Every perk at once, since a real rank-5 pilot carries three.
	u = _unit("FIGHTER")
	u.turn_rate = 2.0; u.cannon_hit_bonus = 0.0
	UnitFactory.apply_wing_perks(u, _wing_data(
		["ACE_PILOT", "DEAD_EYE", "TURN_FIGHTER", "HUNTER", "IRON_GUT", "VETERAN"]))
	ok("all six flags set together",
		u.perk_ace_pilot and u.perk_dead_eye and u.perk_turn_fighter
		and u.perk_hunter and u.perk_iron_gut and u.perk_veteran)
	approx("stat perks apply once each (turn)", u.turn_rate, 2.5)
	approx("stat perks apply once each (accuracy)", u.cannon_hit_bonus, 0.15)


func _test_capital_perks() -> void:
	var u = _unit("FRIGATE")
	UnitFactory.apply_capital_perks(u, _wing_data(["DAMAGE_CONTROL"], [], true))
	ok("DAMAGE_CONTROL sets its flag", u.perk_damage_control)

	u = _unit("FRIGATE")
	u.weapons = [{"kind": "cannon", "damage_mul": 1.0, "range": 100.0},
		{"kind": "missile", "damage_mul": 1.0, "range": 100.0}]
	UnitFactory.apply_capital_perks(u, _wing_data(["GUNNERY_OFFICER"], [], true))
	approx("GUNNERY_OFFICER +10% on CANNONS",
		float((u.weapons[0] as Dictionary)["damage_mul"]), 1.10)
	approx("…and nothing on the missile rack",
		float((u.weapons[1] as Dictionary)["damage_mul"]), 1.0)

	u = _unit("FRIGATE")
	u.detect_range = 600.0
	UnitFactory.apply_capital_perks(u, _wing_data(["SENSOR_OFFICER"], [], true))
	approx("SENSOR_OFFICER +25% sensors", u.detect_range, 750.0)

	# CRASH_RELOAD is per-airframe: it must find the right counter.
	for pair in [["FRIGATE", "surge_charges"], ["DESTROYER", "salvo_charges"],
			["CRUISER", "siege_charges"]]:
		var cap = _unit(String(pair[0]))
		UnitFactory.init_ability_charges(cap, String(pair[0]))
		var before: int = cap.get(String(pair[1]))
		UnitFactory.apply_capital_perks(cap, _wing_data(["CRASH_RELOAD"], [], true))
		eq("CRASH_RELOAD +1 %s on the %s" % [String(pair[1]), String(pair[0])],
			int(cap.get(String(pair[1]))), before + 1)

	u = _unit("CRUISER")
	UnitFactory.apply_capital_perks(u, _wing_data(["VETERAN_CREW"], [], true))
	ok("VETERAN_CREW sets its flag", u.perk_veteran_crew)

	u = _unit("CRUISER")
	u.weapons = [{"kind": "cannon", "damage_mul": 1.0, "range": 200.0}]
	UnitFactory.apply_capital_perks(u, _wing_data(["STEADY_HAND"], [], true))
	approx("STEADY_HAND +20% range on every gun",
		float((u.weapons[0] as Dictionary)["range"]), 240.0)

	u = _unit("FRIGATE")
	UnitFactory.apply_capital_perks(u, _wing_data())
	ok("a captainless capital takes no perks", not u.perk_damage_control)


# ---------------------------------------------------------------------------
# Signature-ability charges — leader-only, one per airframe.
# ---------------------------------------------------------------------------

func _test_ability_charges() -> void:
	var expected := {
		"SCOUT": "ping_charges", "FIGHTER": "splits_charges",
		"HEAVY_FIGHTER": "dive_charges", "BOMBER": "salvo_charges",
		"GUNSHIP": "flak_charges", "RECON": "cloak_charges",
		"FRIGATE": "surge_charges", "DESTROYER": "salvo_charges",
		"CRUISER": "siege_charges",
	}
	for key_v in expected.keys():
		var key: String = String(key_v)
		var field: String = String(expected[key_v])
		var leader = _unit(key)
		leader.craft_idx = 0
		UnitFactory.init_ability_charges(leader, key)
		eq("the %s leader loads 1 %s" % [key, field], int(leader.get(field)), 1)

		var follower = _unit(key)
		follower.craft_idx = 1
		UnitFactory.init_ability_charges(follower, key)
		eq("…and the follower carries none", int(follower.get(field)), 0)

	# Every airframe in WING_STATS is accounted for (SHUTTLE has no ability).
	for key_v in _wing_keys:
		var key: String = String(key_v)
		if key == "SHUTTLE":
			continue
		ok("%s has a signature ability charge" % key, expected.has(key))


# ---------------------------------------------------------------------------
# Determinism — the two RNG consumers.
#
# These assert the NUMBER AND ORDER of draws, not only the result. The enemy
# hangar threads ONE rng through a fixed spawn call sequence, so an extra or
# skipped draw here shifts every later patrol_angle in the sector: a desync in
# multiplayer and a changed golden fixture in single player.
# ---------------------------------------------------------------------------

func _test_tier_roll_draw_count() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	var before: int = rng.state
	eq("an empty tuple rolls 0", UnitFactory.roll_tier_count([], rng), 0)
	eq("…and takes NO draw off the rng", rng.state, before)
	eq("a short tuple rolls 0", UnitFactory.roll_tier_count([1, 0.5], rng), 0)
	eq("…and takes no draw either", rng.state, before)

	# A well-formed tuple takes exactly one randf, always — the bonus is a
	# comparison against that one draw, never a second one.
	var ref := RandomNumberGenerator.new()
	ref.seed = 12345
	var got: int = UnitFactory.roll_tier_count([1, 0.5, 1], rng)
	var want: int = 1 + (1 if ref.randf() < 0.5 else 0)
	eq("the ladder resolves base + bonus", got, want)
	eq("…in exactly one draw", rng.state, ref.state)

	# A zero chance still draws (the comparison runs either way), and a
	# certain chance always takes the bonus.
	rng.seed = 999; ref.seed = 999
	eq("chance 0 never grants the bonus", UnitFactory.roll_tier_count([2, 0.0, 5], rng), 2)
	ref.randf()
	eq("…but still spends its draw", rng.state, ref.state)
	rng.seed = 999; ref.seed = 999
	eq("chance 1 always grants it", UnitFactory.roll_tier_count([1, 1.0, 1], rng), 2)
	ref.randf()
	eq("…for the same single draw", rng.state, ref.state)


func _test_enemy_perk_draw_order() -> void:
	# Tier 1 ladder: always 1, plus a 50% chance of a 2nd — for BOTH charges
	# and perks, which is what makes the draw ORDER observable.
	var tuning := {"charge_grants": [1, 0.5, 1], "perk_grants": [1, 0.5, 1]}

	var u = _unit("FIGHTER", 0, 1)
	# A fixed weapon set pins the perk pool at exactly four entries
	# (ACE_PILOT, TURN_FIGHTER, VETERAN + DEAD_EYE for the missile rack).
	u.weapons = [{"kind": "missile"}, {"kind": "cannon"}]
	u.turn_rate = 2.0

	var rng := RandomNumberGenerator.new()
	rng.seed = 0x51D
	UnitFactory.apply_enemy_wing_perks(u, rng, tuning)

	# Replay the documented sequence by hand: charge roll, perk roll, then one
	# randi_range per perk off a pool that shrinks by one each time.
	var ref := RandomNumberGenerator.new()
	ref.seed = 0x51D
	var n_charges: int = 1 + (1 if ref.randf() < 0.5 else 0)
	var n_perks: int = 1 + (1 if ref.randf() < 0.5 else 0)
	var pool: Array[String] = ["ACE_PILOT", "TURN_FIGHTER", "VETERAN", "DEAD_EYE"]
	var picked: Array[String] = []
	for _i in n_perks:
		var idx: int = ref.randi_range(0, pool.size() - 1)
		picked.append(pool[idx])
		pool.remove_at(idx)
	eq("the enemy wing consumed exactly the documented draw sequence",
		rng.state, ref.state)

	eq("Split-S charges come off the charge ladder", u.splits_charges, n_charges)
	for p: String in picked:
		match p:
			"ACE_PILOT":    ok("picked ACE_PILOT", u.perk_ace_pilot)
			"TURN_FIGHTER": ok("picked TURN_FIGHTER", u.perk_turn_fighter)
			"VETERAN":      ok("picked VETERAN", u.perk_veteran)
			"DEAD_EYE":     ok("picked DEAD_EYE", u.perk_dead_eye)
	ok("…and nothing outside the pool",
		not u.perk_hunter and not u.perk_iron_gut)
	approx("TURN_FIGHTER's stat tweak follows its flag",
		u.turn_rate, 2.5 if u.perk_turn_fighter else 2.0)

	# Same seed, same unit shape → same outcome. (Lockstep's whole contract.)
	var u2 = _unit("FIGHTER", 0, 1)
	u2.weapons = [{"kind": "missile"}, {"kind": "cannon"}]
	var rng2 := RandomNumberGenerator.new()
	rng2.seed = 0x51D
	UnitFactory.apply_enemy_wing_perks(u2, rng2, tuning)
	ok("the same seed grants the same perks",
		u2.perk_ace_pilot == u.perk_ace_pilot
		and u2.perk_dead_eye == u.perk_dead_eye
		and u2.perk_turn_fighter == u.perk_turn_fighter
		and u2.perk_veteran == u.perk_veteran)

	# HUNTER joins the pool only on the capital-killing airframes.
	var bomber = _unit("BOMBER", 0, 1)
	bomber.weapons = [{"kind": "cannon"}]   # no missile → no DEAD_EYE
	var rng3 := RandomNumberGenerator.new()
	rng3.seed = 77
	UnitFactory.apply_enemy_wing_perks(bomber, rng3, {"charge_grants": [0, 0.0, 0],
		"perk_grants": [4, 0.0, 0]})
	ok("a bomber draining the pool never gets DEAD_EYE", not bomber.perk_dead_eye)
	ok("…but is eligible for HUNTER", bomber.perk_hunter)
	ok("…and for the three universal perks",
		bomber.perk_ace_pilot and bomber.perk_turn_fighter and bomber.perk_veteran)
	eq("a BOMBER takes no Split-S charges", bomber.splits_charges, 0)


func _test_enemy_perk_gate() -> void:
	var tuning := {"charge_grants": [1, 0.0, 0], "perk_grants": [1, 0.0, 0]}
	# Player-side wings are never touched, and neither are capitals/props.
	var friendly = _unit("FIGHTER", 0, 0)
	friendly.weapons = [{"kind": "cannon"}]
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var before: int = rng.state
	UnitFactory.apply_enemy_wing_perks(friendly, rng, tuning)
	ok("a team-0 wing gets no enemy perks", not friendly.perk_ace_pilot)
	eq("…and costs no draw", rng.state, before)

	var capital = _unit("cruiser", 0, 1, false)
	capital.weapons = [{"kind": "cannon"}]
	UnitFactory.apply_enemy_wing_perks(capital, rng, tuning)
	ok("a non-wing takes no enemy perks", not capital.perk_ace_pilot)
	eq("…and costs no draw either", rng.state, before)

	# An empty tuning dict (the tier-4 conscript case reaches this shape) is a
	# no-op that still runs its two ladder rolls' guards without drawing.
	var enemy = _unit("FIGHTER", 0, 1)
	enemy.weapons = [{"kind": "cannon"}]
	UnitFactory.apply_enemy_wing_perks(enemy, rng, {})
	ok("an empty tuning grants nothing", not enemy.perk_ace_pilot)
	eq("…and draws nothing", rng.state, before)


# ---------------------------------------------------------------------------
# The view-side halves that stayed on TacticalView.
# ---------------------------------------------------------------------------

func _test_stamp_and_faction_spawned(v: Node) -> void:
	for f in Factions.COUNT:
		var u = TV.TUnit.new()
		u.id = 100 + f
		u.unit_type = "FIGHTER"
		u.roster_idx = -1
		v._stamp_faction(u, f)
		eq("stamp_faction writes the faction (%d)" % f, u.faction, f)
		eq("…and resolves the trait handler", u.traits, FactionHulls.traits(f))

	# _faction_spawned: the stamping half is UnitFactory's, the counters are
	# the view's. A Federation unit (traits == null) must return untouched.
	v._active_factions.clear()
	v._cloak_revealers = 0

	var fed = TV.TUnit.new()
	fed.id = 200
	fed.unit_type = "FIGHTER"
	fed.roster_idx = -1
	fed.hull_damage_mul = 1.0
	v._stamp_faction(fed, Factions.Id.FEDERATION)
	var fed_had_traits: bool = fed.traits != null
	v._faction_spawned(fed)
	if not fed_had_traits:
		approx("a traitless unit keeps its hull multiplier", fed.hull_damage_mul, 1.0)
		eq("…and registers no faction", v._active_factions.size(), 0)

	var revealers := 0
	for f in Factions.COUNT:
		var u = TV.TUnit.new()
		u.id = 300 + f
		u.unit_type = "RECON"
		u.roster_idx = -1
		u.hull_damage_mul = 1.0
		v._stamp_faction(u, f)
		if u.traits == null:
			continue
		var role: String = FactionHulls.role_of("RECON")
		v._faction_spawned(u)
		approx("faction %d RECON divides by its hull multiplier" % f,
			u.hull_damage_mul, 1.0 / FactionHulls.hull_mul(f, role))
		approx("…and carries its cloak-reveal range" ,
			u.cloak_reveal_range, FactionHulls.cloak_reveal_range(f, role))
		if u.cloak_reveal_range > 0.0:
			revealers += 1
		ok("…and registers the faction as active", v._active_factions.has(f))
	eq("the view counted every cloak revealer", v._cloak_revealers, revealers)
	var sorted_copy: Array = v._active_factions.duplicate()
	sorted_copy.sort()
	eq("the active-faction list stays sorted (it feeds the state hash)",
		v._active_factions, sorted_copy)

	v._active_factions.clear()
	v._cloak_revealers = 0


func _test_hull_label_per_faction(v: Node) -> void:
	for f in Factions.COUNT:
		var u = _unit("FIGHTER", f)
		var got: String = v._hull_label(u)
		if u.traits == null:
			eq("a Federation hull keeps its role key (%d)" % f, got, "FIGHTER")
		else:
			eq("faction %d shows its own hull name" % f, got,
				Factions.hull_name(f, FactionHulls.role_of("FIGHTER")).to_upper())
	# A hull outside the role map falls back to the raw type, uppercased.
	var odd = _unit("not_a_hull", Factions.Id.CAVE_CATS)
	eq("an unmapped hull falls back to its type name",
		v._hull_label(odd), "NOT_A_HULL")


# _populate_weapons keeps the roster lookup and the on_weapons hook; the array
# itself must be exactly what the factory builds for a wing with no WingData.
func _test_populate_weapons_matches_the_factory(v: Node) -> void:
	for f in Factions.COUNT:
		for key_v in _wing_keys:
			var key: String = String(key_v)
			var u = _unit(key, f)
			v._populate_weapons(u)
			var want: Array = UnitFactory.make_weapons_for(key, f)
			eq("%s / faction %d populates every hardpoint" % [key, f],
				u.weapons.size(), want.size())
			for i in u.weapons.size():
				var got_w: Dictionary = u.weapons[i]
				var want_w: Dictionary = want[i]
				# The faction on_weapons hook may legitimately retune a row,
				# so compare the fields no hook is allowed to invent.
				eq("%s/f%d slot %d keeps its kind" % [key, f, i],
					String(got_w.get("kind", "")), String(want_w.get("kind", "")))
				approx("%s/f%d slot %d starts off cooldown" % [key, f, i],
					float(got_w["cd"]), 0.0)
				ok("%s/f%d slot %d carries its defaults" % [key, f, i],
					got_w.has("damage_mul") and got_w.has("bias_capital")
					and got_w.has("bias_fighter") and got_w.has("hp_x")
					and got_w.has("hp_y") and got_w.has("torpedo_turn_mul"))


# The carrier loadout keys off CONTROL, not team — a PvP opponent flies the
# same hull you do (RefactorPlan Phase 1, agent #5).
func _test_carrier_keys_off_control_not_team(v: Node) -> void:
	var mine = _unit("carrier", 0, 0, false)
	mine.is_carrier = true
	mine.ai_controlled = false
	v._populate_weapons(mine)
	eq("a human carrier on team 0 flies PLAYER_CARRIER",
		mine.weapons.size(), UnitFactory.make_weapons_for("PLAYER_CARRIER", 0).size())

	var theirs = _unit("carrier", 0, 1, false)
	theirs.is_carrier = true
	theirs.ai_controlled = false
	v._populate_weapons(theirs)
	eq("…and so does a human carrier on team 1",
		theirs.weapons.size(), UnitFactory.make_weapons_for("PLAYER_CARRIER", 0).size())

	var npc = _unit("carrier", 0, 1, false)
	npc.is_carrier = true
	npc.ai_controlled = true
	v._populate_weapons(npc)
	eq("an AI carrier flies the NPC carrier loadout",
		npc.weapons.size(), UnitFactory.make_weapons_for("carrier", 0).size())
