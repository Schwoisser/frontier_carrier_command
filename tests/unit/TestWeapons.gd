extends "res://tests/TestBase.gd"

# =============================================================================
#  TestWeapons — the firing-arc / hardpoint / projectile rework, and the
#  armory label tables.
#
#  Rewritten for RefactorPlan 0.2. The arc, dryness, cooldown, damage-bias and
#  projectile sections used to be hand-copies of TacticalView functions with
#  retyped constants, and they had drifted: MISSILE_TTL was 1.8 against a live
#  5.4, the WING_ORDNANCE copy was wrong in six of ten rows, the damage mirror
#  still subtracted the defender's defense from the damage roll (defense gates
#  HIT CHANCE now, not damage), the "torpedoes fly straight" model predates
#  TORPEDO_TURN homing, and the capital-arc assumptions had the frigate's
#  fore/aft turrets at 45° when the table says 30°.
#
#  Everything below now reads the live tables and calls the live functions on a
#  mounted TacticalView: `_in_arc`, `_weapon_can_fire`, `_wing_is_dry`,
#  `_roll_damage`, `_update_weapons` (cooldown tick), `_spawn_projectile` +
#  `_advance_projectiles`.
# =============================================================================

const TV = preload("res://scripts/ui/TacticalView.gd")
const TacticalScene = preload("res://scenes/TacticalView.tscn")
const Weapons = preload("res://scripts/data/Weapons.gd")
const Factions = preload("res://scripts/data/Factions.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")

const SEED: int = 0x5EED_7EA7
const SECTORS: int = 18


func _init() -> void:
	super("Weapons")


func run() -> void:
	GameManager.new_campaign(SECTORS, SEED)
	var v := _mount()

	_test_in_arc_basic(v)
	_test_in_arc_wraparound(v)
	_test_in_arc_omni(v)
	_test_weapon_can_fire(v)
	_test_cooldown_tick(v)
	_test_damage_bias_capital(v)
	_test_damage_bias_fighter(v)
	_test_damage_ignores_defender_defense(v)
	_test_missile_homing_hit(v)
	_test_missile_cannot_catch_a_faster_target(v)
	_test_torpedo_tracks_but_flies_its_speed(v)
	_test_wing_dryness(v)
	_test_wing_ordnance_consistency()
	_test_capital_arc_coverage(v)

	_unmount(v)
	GameManager.new_campaign(SECTORS, SEED)

	_test_slot_label_table_shape()
	_test_slot_labels_per_faction()
	_test_derived_slot_labels()
	_test_slot_classes_match_hardpoints()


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


# Real TUnits, built bare so a test controls exactly what the function reads.
func _craft(v: Node, id: int, team: int, type_key: String, pos: Vector2,
		is_wing: bool = true):
	var u = TV.TUnit.new()
	u.id = id
	u.team = team
	u.is_wing = is_wing
	u.unit_type = type_key
	u.position = pos
	u.hull = 1.0
	u.defense = 0.0
	v._units[u.id] = u
	return u


# Only `units` are in the sector, the spatial grids are empty, and nothing is
# cloaked / hazardous — the controlled stage for a weapon test.
func _stage(v: Node) -> void:
	v._units.clear()
	v._wing_index.clear()
	v._projectiles.clear()
	v._tracers.clear()
	v._grid_t0.clear()
	v._grid_t1.clear()
	v._hazards = []
	v._asteroid_hazards = []
	v._pings = []
	v._cloak_revealers = 0
	v._mission_time = 0.0


# ---------------------------------------------------------------------------
# _in_arc — the real cone test
# ---------------------------------------------------------------------------

func _test_in_arc_basic(v: Node) -> void:
	# Shooter facing right (0 rad), forward cannon cone (half = ARC_NARROW).
	var s := Vector2.ZERO
	ok("dead ahead is in the forward cone",
		v._in_arc(0.0, s, Vector2(100.0, 0.0), 0.0, Weapons.ARC_NARROW))
	ok("10° off-axis is still inside a 12.5° half-cone",
		v._in_arc(0.0, s, Vector2(100.0, 17.6), 0.0, Weapons.ARC_NARROW))
	ok("15° off-axis is outside it",
		not v._in_arc(0.0, s, Vector2(100.0, 26.8), 0.0, Weapons.ARC_NARROW))
	ok("90° off-axis is outside it",
		not v._in_arc(0.0, s, Vector2(0.0, 100.0), 0.0, Weapons.ARC_NARROW))
	# Rear turret (arc_center = PI, half = ARC_REAR): dead aft is in.
	ok("dead aft hits the rear turret",
		v._in_arc(0.0, s, Vector2(-100.0, 0.0), PI, Weapons.ARC_REAR))
	ok("dead ahead does not",
		not v._in_arc(0.0, s, Vector2(100.0, 0.0), PI, Weapons.ARC_REAR))
	# A target on top of the shooter is always in arc (degenerate bearing).
	ok("a zero-length bearing is treated as in arc",
		v._in_arc(0.0, s, s, 0.0, Weapons.ARC_NARROW))


func _test_in_arc_wraparound(v: Node) -> void:
	var s := Vector2.ZERO
	ok("facing PI, target left, the wraparound holds",
		v._in_arc(PI, s, Vector2(-100.0, 0.0), 0.0, Weapons.ARC_NARROW))
	# Facing PI/2 is "down" in Godot screen space.
	ok("facing down, a target below is dead ahead",
		v._in_arc(PI / 2.0, s, Vector2(0.0, 100.0), 0.0, Weapons.ARC_NARROW))
	ok("facing down, a target above is in the rear arc",
		v._in_arc(PI / 2.0, s, Vector2(0.0, -100.0), PI, Weapons.ARC_REAR))


func _test_in_arc_omni(v: Node) -> void:
	var s := Vector2.ZERO
	ok("ARC_OMNI is at or past PI, which is what makes it omni",
		Weapons.ARC_OMNI >= PI)
	for ang in [0.0, PI / 4.0, PI / 2.0, PI, -PI / 2.0]:
		var t := s + Vector2(cos(ang), sin(ang)) * 80.0
		ok("an omni turret bears at %.2f rad" % ang,
			v._in_arc(0.0, s, t, 0.0, Weapons.ARC_OMNI))


# ---------------------------------------------------------------------------
# Dryness / ordnance — real _weapon_can_fire and _wing_is_dry
# ---------------------------------------------------------------------------

func _test_weapon_can_fire(v: Node) -> void:
	_stage(v)
	var fighter = _craft(v, 1, 0, "FIGHTER", Vector2.ZERO)
	fighter.ammo = 20; fighter.missiles = 8; fighter.torpedoes = 0
	var empty = _craft(v, 2, 0, "BOMBER", Vector2.ZERO)
	var capital = _craft(v, 3, 0, "FRIGATE", Vector2.ZERO)
	var w_cannon  := {"ordnance": "ammo"}
	var w_missile := {"ordnance": "missile"}
	var w_torp    := {"ordnance": "torpedo"}
	var w_capital := {"ordnance": "none"}
	ok("a stocked cannon can fire",  v._weapon_can_fire(fighter, w_cannon))
	ok("a stocked missile can fire", v._weapon_can_fire(fighter, w_missile))
	ok("a dry torpedo cannot",       not v._weapon_can_fire(fighter, w_torp))
	ok("an empty bomber's cannon cannot",  not v._weapon_can_fire(empty, w_cannon))
	ok("an empty bomber's missile cannot", not v._weapon_can_fire(empty, w_missile))
	ok("an empty bomber's torpedo cannot", not v._weapon_can_fire(empty, w_torp))
	ok("a capital gun draws no magazine",  v._weapon_can_fire(capital, w_capital))


func _test_wing_dryness(v: Node) -> void:
	_stage(v)
	# Real hardpoints, real counters: a Heavy Fighter stays in the fight while
	# ANY of its magazines holds something.
	var hf = _craft(v, 1, 0, "HEAVY_FIGHTER", Vector2.ZERO)
	v._populate_weapons(hf)
	ok("the Heavy Fighter has hardpoints", not hf.weapons.is_empty())
	hf.ammo = 24; hf.missiles = 10; hf.torpedoes = 1
	ok("fully stocked: not dry", not v._wing_is_dry(hf))
	hf.ammo = 0
	ok("cannons empty, missiles left: not dry", not v._wing_is_dry(hf))
	hf.missiles = 0; hf.torpedoes = 0; hf.ammo = 5
	ok("missiles empty, cannons left: not dry", not v._wing_is_dry(hf))
	hf.ammo = 0
	ok("everything empty: dry", v._wing_is_dry(hf))

	# A Shuttle has no weapons at all, so it is never dry (nothing to run out of).
	var shuttle = _craft(v, 2, 0, "SHUTTLE", Vector2.ZERO)
	v._populate_weapons(shuttle)
	ok("the Shuttle carries no hardpoints", shuttle.weapons.is_empty())
	ok("…and so is never dry", not v._wing_is_dry(shuttle))

	# Capital wings fire on "none" ordnance — never dry either.
	for key: String in ["FRIGATE", "DESTROYER", "CRUISER"]:
		var cap = _craft(v, 10, 0, key, Vector2.ZERO)
		v._populate_weapons(cap)
		ok("a %s has hardpoints" % key, not cap.weapons.is_empty())
		ok("…and is never dry" , not v._wing_is_dry(cap))


# Every ordnance counter a hull's hardpoints drain must be a counter that hull
# actually carries. Both tables are read live — the old copy of WING_ORDNANCE
# was wrong in six rows and could not have caught anything.
func _test_wing_ordnance_consistency() -> void:
	for key_v in Weapons.WING_ORDNANCE.keys():
		var key: String = String(key_v)
		var ord: Array = Weapons.WING_ORDNANCE[key]
		eq("%s ordnance row is [missiles, ammo, torpedoes]" % key, ord.size(), 3)
		var guns: Array = Weapons.WEAPONS_TABLE.get(key, [])
		for w_v in guns:
			var w: Dictionary = w_v
			match String(w.get("ordnance", "none")):
				"missile":
					ok("%s carries missiles for its missile rack" % key, int(ord[0]) > 0)
				"ammo":
					ok("%s carries ammo for its cannons" % key, int(ord[1]) > 0)
				"torpedo":
					ok("%s carries torpedoes for its tubes" % key, int(ord[2]) > 0)
				"none":
					pass
	# And every wing airframe has a magazine row at all.
	for key_v in Weapons.WING_SLOT_CLASS.keys():
		ok("%s has an ordnance row" % String(key_v),
			Weapons.WING_ORDNANCE.has(String(key_v)))


# ---------------------------------------------------------------------------
# Cooldowns — the real per-tick decrement inside _update_weapons
#
# With both spatial grids empty the weapon pass takes its documented "quiet
# sector" path: tick every cooldown, fire nothing.
# ---------------------------------------------------------------------------

func _test_cooldown_tick(v: Node) -> void:
	_stage(v)
	var u = _craft(v, 1, 0, "FIGHTER", Vector2.ZERO)
	v._populate_weapons(u)
	ok("the fighter has hardpoints", not u.weapons.is_empty())
	for w_v in u.weapons:
		(w_v as Dictionary)["cd"] = 0.45
	v._update_weapons(0.1)
	approx("cd 0.35 after 0.1 s", float((u.weapons[0] as Dictionary)["cd"]), 0.35)
	v._update_weapons(0.5)
	approx("cd clamped at 0", float((u.weapons[0] as Dictionary)["cd"]), 0.0)
	v._update_weapons(1.0)
	approx("cd stays at 0", float((u.weapons[0] as Dictionary)["cd"]), 0.0)
	eq("nothing fired in an empty sector", v._tracers.size(), 0)


# ---------------------------------------------------------------------------
# Damage roll — real _roll_damage
# ---------------------------------------------------------------------------

func _bias_pair(v: Node, w: Dictionary, key: int) -> Array:
	_stage(v)
	var attacker = _craft(v, 1, 0, "BOMBER", Vector2.ZERO)
	attacker.attack_power = 1.30
	var capital = _craft(v, 2, 1, "cruiser", Vector2(100.0, 0.0), false)
	var fighter = _craft(v, 3, 1, "FIGHTER", Vector2(100.0, 0.0))
	return [
		v._roll_damage(attacker, w, capital, key),
		v._roll_damage(attacker, w, fighter, key),
	]


func _test_damage_bias_capital(v: Node) -> void:
	# A bomber's forward heavy cannon: bias_capital 1.6.
	var w := {"damage_mul": 0.85, "bias_capital": 1.6, "bias_fighter": 1.0}
	var d := _bias_pair(v, w, 1234)
	ok("an anti-capital gun hurts a cruiser more than a fighter, same roll key",
		float(d[0]) > float(d[1]))
	approx("…by exactly the bias ratio", float(d[0]) / maxf(float(d[1]), 1e-9), 1.6, 0.0001)


func _test_damage_bias_fighter(v: Node) -> void:
	# A bomber's rear turret: bias_fighter 1.5.
	var w := {"damage_mul": 0.35, "bias_capital": 1.0, "bias_fighter": 1.5}
	var d := _bias_pair(v, w, 7)
	ok("an anti-fighter turret hurts a fighter more than a capital, same roll key",
		float(d[1]) > float(d[0]))
	approx("…by exactly the bias ratio", float(d[1]) / maxf(float(d[0]), 1e-9), 1.5, 0.0001)


# REGRESSION GUARD, changed deliberately: the old mirror computed
# max(0, att_roll - def_roll). The live formula does NOT subtract defense —
# defense is evasion and gates hit chance / impact rolls instead. Two
# defenders of the same class with different defense must take identical
# damage from the same roll key.
func _test_damage_ignores_defender_defense(v: Node) -> void:
	_stage(v)
	var attacker = _craft(v, 1, 0, "BOMBER", Vector2.ZERO)
	attacker.attack_power = 1.30
	var slow = _craft(v, 2, 1, "FIGHTER", Vector2(100.0, 0.0))
	slow.defense = 0.0
	var nimble = _craft(v, 3, 1, "FIGHTER", Vector2(100.0, 0.0))
	nimble.defense = 0.95
	var w := {"damage_mul": 1.0, "bias_capital": 1.0, "bias_fighter": 1.0}
	approx("defense does not reduce the damage roll",
		v._roll_damage(attacker, w, slow, 99),
		v._roll_damage(attacker, w, nimble, 99), 0.00001)
	ok("…and the roll is non-zero", v._roll_damage(attacker, w, slow, 99) > 0.0)


# ---------------------------------------------------------------------------
# Projectiles — real _spawn_projectile + _advance_projectiles
# ---------------------------------------------------------------------------

const _RACK := {"kind": "missile", "damage_mul": 1.0, "bias_capital": 1.0,
	"bias_fighter": 1.0, "hp_x": 0.0, "hp_y": 0.0}

const _DT := 1.0 / 60.0


func _test_missile_homing_hit(v: Node) -> void:
	_stage(v)
	var shooter = _craft(v, 1, 0, "FIGHTER", Vector2.ZERO)
	shooter.attack_power = 1.0
	var target = _craft(v, 2, 1, "FIGHTER", Vector2(250.0, 30.0))
	target.defense = 0.0            # never jinks — the impact must register
	v._spawn_projectile(shooter, _RACK, target, "missile",
		Weapons.MISSILE_SPEED, Weapons.MISSILE_TTL)
	eq("one missile in flight", v._projectiles.size(), 1)
	var steps := 0
	var cap := int(Weapons.MISSILE_TTL / _DT) + 4
	while not v._projectiles.is_empty() and steps < cap:
		v._advance_projectiles(_DT)
		steps += 1
	ok("the missile resolved before its TTL ran out", steps < cap)
	ok("…by hitting: the target lost hull", target.hull < 1.0)
	ok("…well inside the TTL", float(steps) * _DT < Weapons.MISSILE_TTL)
	_stage(v)


func _test_missile_cannot_catch_a_faster_target(v: Node) -> void:
	_stage(v)
	var shooter = _craft(v, 1, 0, "FIGHTER", Vector2.ZERO)
	shooter.attack_power = 1.0
	var runner = _craft(v, 2, 1, "FIGHTER", Vector2(0.0, 1200.0))
	runner.defense = 0.0
	runner.velocity = Vector2(0.0, Weapons.MISSILE_SPEED * 1.2)
	v._spawn_projectile(shooter, _RACK, runner, "missile",
		Weapons.MISSILE_SPEED, Weapons.MISSILE_TTL)
	var cap := int(Weapons.MISSILE_TTL / _DT) + 4
	for _i in cap:
		runner.position += runner.velocity * _DT
		v._advance_projectiles(_DT)
	ok("the missile expired", v._projectiles.is_empty())
	ok("…without ever catching a target faster than it", runner.hull >= 1.0)
	_stage(v)


# The old suite asserted torpedoes fly in a straight line. They do not — they
# home at TORPEDO_TURN. What is still true is the speed: a torpedo launched at
# a target dead ahead covers TORPEDO_SPEED px per second with no lateral drift,
# because homing has nothing to correct.
func _test_torpedo_tracks_but_flies_its_speed(v: Node) -> void:
	_stage(v)
	ok("torpedoes home", Weapons.TORPEDO_TURN > 0.0)
	ok("…more slowly than missiles", Weapons.TORPEDO_TURN < Weapons.MISSILE_TURN)
	var shooter = _craft(v, 1, 0, "BOMBER", Vector2.ZERO)
	shooter.attack_power = 1.0
	# Far enough that one second of flight cannot reach it.
	var target = _craft(v, 2, 1, "cruiser", Vector2(2000.0, 0.0), false)
	target.defense = 0.0
	var rack := {"kind": "torpedo", "damage_mul": 1.0, "bias_capital": 1.0,
		"bias_fighter": 1.0, "hp_x": 0.0, "hp_y": 0.0}
	v._spawn_projectile(shooter, rack, target, "torpedo",
		Weapons.TORPEDO_SPEED, Weapons.TORPEDO_TTL)
	for _i in 60:
		v._advance_projectiles(_DT)
	eq("the torpedo is still in flight", v._projectiles.size(), 1)
	if v._projectiles.size() == 1:
		var p: Dictionary = v._projectiles[0]
		var pos: Vector2 = p["pos"]
		approx("it covered TORPEDO_SPEED px in one second", pos.x,
			Weapons.TORPEDO_SPEED, 5.0)
		approx("…with no lateral drift toward a target dead ahead", pos.y, 0.0, 1.0)
	# The design envelope the TTL exists to cover: the longest capital tube.
	ok("TORPEDO_SPEED * TORPEDO_TTL covers the 1280 px capital tube",
		Weapons.TORPEDO_SPEED * Weapons.TORPEDO_TTL >= 1280.0)
	_stage(v)


# ---------------------------------------------------------------------------
# Capital arcs — read off the live WEAPONS_TABLE, resolved with the real
# _in_arc. The frigate's fore/aft turrets are 30° half-cones (the old mirror
# assumed 45°), and the frigate mounts a PORT sponson with no starboard twin —
# dead-starboard is screened by the omni missile rack alone.
# ---------------------------------------------------------------------------

# How many hardpoints of `hull_key` with kind `kind` bear on a target at
# `bearing` radians off the nose.
func _guns_bearing(v: Node, hull_key: String, kind: String, bearing: float) -> int:
	var n := 0
	var tgt := Vector2(cos(bearing), sin(bearing)) * 400.0
	for w_v in Weapons.WEAPONS_TABLE.get(hull_key, []):
		var w: Dictionary = w_v
		if String(w.get("kind", "")) != kind:
			continue
		if v._in_arc(0.0, Vector2.ZERO, tgt,
				float(w.get("arc_center", 0.0)), float(w.get("arc_half", 0.0))):
			n += 1
	return n


func _test_capital_arc_coverage(v: Node) -> void:
	var fore := 0.0
	var aft := PI
	var stbd := PI / 2.0      # +y with facing 0 is the starboard beam
	var port := -PI / 2.0

	# Frigate — fore and aft only, plus one PORT sponson.
	ok("a frigate's cannons bear dead ahead",
		_guns_bearing(v, "FRIGATE", "cannon", fore) >= 1)
	ok("…and dead astern", _guns_bearing(v, "FRIGATE", "cannon", aft) >= 1)
	ok("…and to port", _guns_bearing(v, "FRIGATE", "cannon", port) >= 1)
	eq("…but no cannon bears to starboard — the frigate's blind side",
		_guns_bearing(v, "FRIGATE", "cannon", stbd), 0)
	ok("its omni AA rack screens that quadrant instead",
		_guns_bearing(v, "FRIGATE", "missile", stbd) >= 1)

	# Cruiser — broadsides both sides.
	ok("a cruiser's port broadside bears",
		_guns_bearing(v, "CRUISER", "cannon", port) >= 1)
	ok("…and its starboard broadside",
		_guns_bearing(v, "CRUISER", "cannon", stbd) >= 1)

	# Destroyer — AA secondaries both beams, main batteries fore and aft.
	ok("a destroyer's fore battery bears ahead",
		_guns_bearing(v, "DESTROYER", "cannon", fore) >= 1)
	ok("…its aft battery astern",
		_guns_bearing(v, "DESTROYER", "cannon", aft) >= 1)
	ok("…and its AA secondaries on both beams",
		_guns_bearing(v, "DESTROYER", "cannon", port) >= 1
			and _guns_bearing(v, "DESTROYER", "cannon", stbd) >= 1)
	# Its forward torpedo tubes are a 30° half-cone: 25° off-axis is in, 35° out.
	ok("the destroyer's torpedo tubes cover 25° off-axis",
		_guns_bearing(v, "DESTROYER", "torpedo", deg_to_rad(25.0)) >= 1)
	eq("…and not 35°",
		_guns_bearing(v, "DESTROYER", "torpedo", deg_to_rad(35.0)), 0)


# ---------------------------------------------------------------------------
# Armory hardpoint labels — WING_SLOT_LABEL must stay strictly parallel to
# WING_SLOT_CLASS, and every faction's slot list must resolve to one label per
# slot. A slot past the end of its label list used to render "Slot N".
# ---------------------------------------------------------------------------
func _test_slot_label_table_shape() -> void:
	for key_v in Weapons.WING_SLOT_CLASS.keys():
		var key: String = String(key_v)
		var classes: Array = Weapons.WING_SLOT_CLASS[key]
		ok("%s has a WING_SLOT_LABEL entry" % key,
			Weapons.WING_SLOT_LABEL.has(key))
		var labels: Array = Weapons.WING_SLOT_LABEL.get(key, [])
		eq("%s label count matches slot count" % key, labels.size(), classes.size())
		for i in labels.size():
			ok("%s label %d is not empty" % [key, i],
				String(labels[i]).strip_edges() != "")
	# And nothing in the label table that no longer has slots behind it.
	for key_v in Weapons.WING_SLOT_LABEL.keys():
		ok("label key %s still exists in WING_SLOT_CLASS" % String(key_v),
			Weapons.WING_SLOT_CLASS.has(key_v))
	# Every slot class the tables use can be named on its own, for the hulls
	# that bring their own layout.
	for key_v in Weapons.WING_SLOT_CLASS.keys():
		var all_classes: Array = Weapons.WING_SLOT_CLASS[key_v]
		for c_v in all_classes:
			ok("slot class %s has a fallback label" % String(c_v),
				Weapons.SLOT_CLASS_LABEL.has(String(c_v)))


func _test_slot_labels_per_faction() -> void:
	# Faction hulls replace the whole slot list, so labels resolve per
	# (faction, role) — not per role alone.
	for f in Factions.COUNT:
		for key_v in Weapons.WING_SLOT_CLASS.keys():
			var key: String = String(key_v)
			var classes: Array = FactionHulls.slot_classes(f, key)
			var labels: Array = FactionHulls.slot_labels(f, key)
			eq("faction %d %s: one label per slot" % [f, key],
				labels.size(), classes.size())
			for i in labels.size():
				var lbl: String = String(labels[i])
				ok("faction %d %s label %d is not empty" % [f, key, i],
					lbl.strip_edges() != "")
				ok("faction %d %s label %d is not a placeholder" % [f, key, i],
					not lbl.begins_with("Slot "))
	# A faction layout must not borrow the Federation's labels for a slot list
	# of its own — Lyceum's Prism carries 2 slots where a Fighter carries 5.
	var lyc_fighter: Array = FactionHulls.slot_classes(Factions.Id.LYCEUM, "FIGHTER")
	var fed_fighter: Array = Weapons.WING_SLOT_CLASS["FIGHTER"]
	# Content, not size: a rebalance giving Lyceum five fighter slots would
	# fail a size comparison on perfectly correct code.
	ok("Lyceum FIGHTER has its own slot layout",
		not _same_list(lyc_fighter, fed_fighter))
	eq("Lyceum FIGHTER labels follow its own layout",
		FactionHulls.slot_labels(Factions.Id.LYCEUM, "FIGHTER").size(),
		lyc_fighter.size())
	# The arc trap: the Cave Cats Prowler and the Litany Verger carry a slot
	# CLASS list identical to the Federation frigate but mount those guns on
	# different arcs, so they must NOT inherit the Federation's directional
	# names ("Aft Cannon" on a hull whose second gun points forward).
	for fac: int in [Factions.Id.CAVE_CATS, Factions.Id.LITANY]:
		var cls: Array = FactionHulls.slot_classes(fac, "FRIGATE")
		if not _same_list(cls, Weapons.WING_SLOT_CLASS["FRIGATE"]):
			continue
		var lbl: Array = FactionHulls.slot_labels(fac, "FRIGATE")
		ok("faction %d FRIGATE does not borrow Federation arc names" % fac,
			not _same_list(lbl, Weapons.federation_slot_labels("FRIGATE")))
		eq("faction %d FRIGATE still has one label per slot" % fac,
			lbl.size(), cls.size())
	# The Federation itself keeps the hand-written list (its hulls declare no
	# slot_classes at all, which is what selects the authored path).
	eq("Federation FIGHTER keeps the authored labels",
		FactionHulls.slot_labels(Factions.Id.FEDERATION, "FIGHTER"),
		Weapons.federation_slot_labels("FIGHTER"))
	# Repeats are numbered in the authored table too — the Heavy Fighter has
	# four consecutive "Medium Cannon" rows, which read as one block otherwise.
	var hf: Array = Weapons.federation_slot_labels("HEAVY_FIGHTER")
	ok("repeated authored labels are numbered",
		String(hf[0]) == "Medium Cannon 1" and String(hf[3]) == "Medium Cannon 4")
	var distinct: Dictionary = {}
	for l in hf:
		distinct[String(l)] = true
	eq("so every Heavy Fighter slot row is distinct", distinct.size(), hf.size())


# Element-wise list equality (Array == is element-wise in GDScript, but this
# reads clearer at the call sites and tolerates mixed int/String entries).
func _same_list(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		if String(a[i]) != String(b[i]):
			return false
	return true


func _test_derived_slot_labels() -> void:
	# A class that appears once keeps its plain name; a repeat is numbered so
	# the hardpoint rows stay tellable apart.
	eq("single slot class is unnumbered",
		Weapons.derived_slot_labels(["MISSILE"]), ["Missile Rack"])
	eq("repeated slot classes are numbered",
		Weapons.derived_slot_labels(["M_CANNON", "M_CANNON", "TORPEDO"]),
		["Medium Cannon 1", "Medium Cannon 2", "Torpedo Bay"])
	eq("an unknown slot class still gets a readable label",
		Weapons.derived_slot_labels(["PLASMA_LANCE"]), ["Plasma Lance"])
	eq("no slots, no labels", Weapons.derived_slot_labels([]), [])


# Every armory slot must correspond to a real hardpoint. `_apply_weapon_variants`
# iterates `u.weapons`, so a slot past the end of the weapons array can be
# selected and CHARGED FOR in the armory and then never applied — and with
# per-class labels it now reads as a real gun rather than an obvious
# "Slot N" placeholder, which is what makes the mismatch worth pinning.
func _test_slot_classes_match_hardpoints() -> void:
	for f in Factions.COUNT:
		for key_v in Weapons.WING_SLOT_CLASS.keys():
			var key: String = String(key_v)
			var classes: Array = FactionHulls.slot_classes(f, key)
			var guns: Array = FactionHulls.weapons(f, key)
			eq("faction %d %s: one armory slot per hardpoint" % [f, key],
				classes.size(), guns.size())
