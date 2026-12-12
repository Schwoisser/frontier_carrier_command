extends "res://tests/TestBase.gd"

# =============================================================================
#  TestWeapons — covers the firing-arc / hardpoint / projectile rework in
#  TacticalView.gd. Pure-logic mirrors (no Node2D), same pattern as
#  TestOrdnance and TestNewFeatures.
#
#  What's covered:
#    * _in_arc (cone test, wraparound, omni)
#    * weapon dryness & ordnance drain
#    * cooldown tick
#    * damage roll with anti-capital / anti-fighter bias
#    * missile homing simulation (hits a still target, misses a fast one)
#    * a sanity check that the per-wing-type weapon coverage matches the
#      WING_ORDNANCE table (a wing cannot have a weapon that drains a counter
#      it doesn't carry)
#    * the armory label tables: WING_SLOT_LABEL stays parallel to
#      WING_SLOT_CLASS, and every faction hull's slot list resolves to a full
#      set of labels (the "Slot N" placeholder bug)
# =============================================================================

const Weapons = preload("res://scripts/data/Weapons.gd")
const Factions = preload("res://scripts/data/Factions.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")

const ARC_NARROW   := 0.21817   # 12.5°
const ARC_MISSILE  := 0.30543   # 17.5°
const ARC_QUARTER  := 0.52360   # 30°
const ARC_BROAD    := 0.78540   # 45°
const ARC_REAR     := 1.57080   # 90°
const ARC_OMNI     := 3.15

const DAMAGE_SCALE  := 0.10
const MISSILE_SPEED := 380.0
const MISSILE_TURN  := 3.0
const MISSILE_TTL   := 1.8
const MISSILE_HIT_R := 14.0


func _init() -> void:
	super("Weapons")


func run() -> void:
	_test_in_arc_basic()
	_test_in_arc_wraparound()
	_test_in_arc_omni()
	_test_weapon_can_fire()
	_test_cooldown_tick()
	_test_damage_bias_capital()
	_test_damage_bias_fighter()
	_test_missile_homing_hit()
	_test_missile_homing_miss_fast()
	_test_torpedo_straight_flight()
	_test_wing_dryness()
	_test_wing_ordnance_consistency()
	_test_capital_blind_spot()
	_test_slot_label_table_shape()
	_test_slot_labels_per_faction()
	_test_derived_slot_labels()
	_test_slot_classes_match_hardpoints()


# ---------------------------------------------------------------------------
# Mirror of _in_arc
# ---------------------------------------------------------------------------
func _in_arc(facing: float, from_pos: Vector2, target_pos: Vector2,
		arc_center: float, arc_half: float) -> bool:
	if arc_half >= PI:
		return true
	var diff := target_pos - from_pos
	if diff.length_squared() < 0.001:
		return true
	var rel := wrapf(diff.angle() - facing - arc_center, -PI, PI)
	return absf(rel) <= arc_half


func _test_in_arc_basic() -> void:
	# Shooter facing right (0 rad), front cone 25° (half = 12.5°)
	var s := Vector2(0, 0)
	ok("dead ahead is in front cone",
		_in_arc(0.0, s, Vector2(100, 0), 0.0, ARC_NARROW))
	ok("10° off-axis still in 12.5° half-cone",
		_in_arc(0.0, s, Vector2(100, 17.6), 0.0, ARC_NARROW))   # atan(17.6/100) ≈ 10°
	ok("15° off-axis is OUT of 12.5° half-cone",
		not _in_arc(0.0, s, Vector2(100, 26.8), 0.0, ARC_NARROW))   # ≈15°
	# 25° front cone, target 90° to the side → out
	ok("90° off-axis target is out of front cone",
		not _in_arc(0.0, s, Vector2(0, 100), 0.0, ARC_NARROW))
	# Rear turret (arc_center = PI, half = 90°): target dead aft is in
	ok("dead-aft target hits rear turret",
		_in_arc(0.0, s, Vector2(-100, 0), PI, ARC_REAR))
	ok("dead-ahead target NOT in rear turret",
		not _in_arc(0.0, s, Vector2(100, 0), PI, ARC_REAR))


func _test_in_arc_wraparound() -> void:
	# Shooter facing PI (left). Target also to the left.
	var s := Vector2(0, 0)
	ok("facing PI, target left, wraparound holds",
		_in_arc(PI, s, Vector2(-100, 0), 0.0, ARC_NARROW))
	# Shooter facing PI/2 (down — +y in Godot screen space). Target at (0, 100)
	# is along +y, so directly ahead.
	ok("facing down, target below is dead ahead",
		_in_arc(PI / 2.0, s, Vector2(0, 100), 0.0, ARC_NARROW))
	# Same shooter, target above (-y) is directly behind
	ok("facing down, target above is in rear arc",
		_in_arc(PI / 2.0, s, Vector2(0, -100), PI, ARC_REAR))


func _test_in_arc_omni() -> void:
	var s := Vector2(0, 0)
	# Omni turret hits any direction
	for ang in [0.0, PI / 4.0, PI / 2.0, PI, -PI / 2.0]:
		var t := s + Vector2(cos(ang), sin(ang)) * 80.0
		ok("omni hits at %.2f rad" % ang,
			_in_arc(0.0, s, t, 0.0, ARC_OMNI))


# ---------------------------------------------------------------------------
# _weapon_can_fire mirror
# ---------------------------------------------------------------------------
func _weapon_can_fire(unit: Dictionary, w: Dictionary) -> bool:
	match String(w.get("ordnance", "none")):
		"ammo":    return int(unit.get("ammo", 0)) > 0
		"missile": return int(unit.get("missiles", 0)) > 0
		"torpedo": return int(unit.get("torpedoes", 0)) > 0
		"none":    return true
	return false


func _test_weapon_can_fire() -> void:
	var fighter := {"ammo": 20, "missiles": 8, "torpedoes": 0}
	var bomber  := {"ammo": 0,  "missiles": 0, "torpedoes": 0}
	var capital := {"ammo": 0,  "missiles": 0, "torpedoes": 0}
	var w_cannon  := {"ordnance": "ammo"}
	var w_missile := {"ordnance": "missile"}
	var w_torp    := {"ordnance": "torpedo"}
	var w_capital := {"ordnance": "none"}
	ok("fighter cannon can fire",  _weapon_can_fire(fighter, w_cannon))
	ok("fighter missile can fire", _weapon_can_fire(fighter, w_missile))
	ok("fighter torp dry",         not _weapon_can_fire(fighter, w_torp))
	ok("dry bomber cannon",        not _weapon_can_fire(bomber, w_cannon))
	ok("dry bomber missile",       not _weapon_can_fire(bomber, w_missile))
	ok("dry bomber torp",          not _weapon_can_fire(bomber, w_torp))
	ok("capital fires unlimited",  _weapon_can_fire(capital, w_capital))


# ---------------------------------------------------------------------------
# Cooldown tick mirror
# ---------------------------------------------------------------------------
func _tick_cd(w: Dictionary, delta: float) -> void:
	if w["cd"] > 0.0:
		w["cd"] = maxf(0.0, w["cd"] - delta)


func _test_cooldown_tick() -> void:
	var w := {"cd": 0.45, "cd_max": 0.45}
	_tick_cd(w, 0.1)
	approx("cd 0.35 after 0.1 s", w["cd"], 0.35)
	_tick_cd(w, 0.5)
	approx("cd clamped at 0", w["cd"], 0.0)
	# Past zero stays at zero
	_tick_cd(w, 1.0)
	approx("cd stays at 0", w["cd"], 0.0)


# ---------------------------------------------------------------------------
# Damage bias mirror — anti-capital and anti-fighter weighting
# ---------------------------------------------------------------------------
func _bias_for_target(w: Dictionary, target: Dictionary) -> float:
	if target.get("capital", false):
		return float(w.get("bias_capital", 1.0))
	if target.get("fighter", false):
		return float(w.get("bias_fighter", 1.0))
	return 1.0


func _roll_damage_seeded(seed_val: int, attacker_pow: float, w: Dictionary,
		defender_def: float, defender: Dictionary) -> float:
	seed(seed_val)
	var dmul := float(w.get("damage_mul", 1.0))
	var bias := _bias_for_target(w, defender)
	var att := randf() * attacker_pow * dmul * bias
	var def := randf() * defender_def
	return maxf(0.0, att - def) * DAMAGE_SCALE


func _test_damage_bias_capital() -> void:
	# Bomber forward heavy cannon: bias_capital = 1.6, damage_mul 0.85
	var w := {"damage_mul": 0.85, "bias_capital": 1.6, "bias_fighter": 1.0}
	var capital := {"capital": true}
	var fighter := {"fighter": true}
	# Same seed — capital target takes more damage than fighter target.
	# Use defender_def = 0 so the maxf(0, att - def) clamp can't mask the bias
	# multiplier when both seeds happen to roll low.
	var d_cap := _roll_damage_seeded(42, 1.30, w, 0.0, capital)
	var d_ftr := _roll_damage_seeded(42, 1.30, w, 0.0, fighter)
	ok("anti-capital cannon hurts cruiser more than fighter (same seed)",
		d_cap > d_ftr)


func _test_damage_bias_fighter() -> void:
	# Bomber rear turret: bias_fighter = 1.5
	var w := {"damage_mul": 0.35, "bias_capital": 1.0, "bias_fighter": 1.5}
	var capital := {"capital": true}
	var fighter := {"fighter": true}
	var d_cap := _roll_damage_seeded(7, 1.30, w, 0.0, capital)
	var d_ftr := _roll_damage_seeded(7, 1.30, w, 0.0, fighter)
	ok("anti-fighter rear turret hurts fighter more than capital (same seed)",
		d_ftr > d_cap)


# ---------------------------------------------------------------------------
# Missile homing simulation — moving point with a turn-rate cap
# ---------------------------------------------------------------------------
func _simulate_missile(start: Vector2, vel0: Vector2,
		target_path: Callable, ttl: float, dt: float) -> Dictionary:
	var pos := start
	var vel := vel0
	var t := 0.0
	while t < ttl:
		var tgt: Vector2 = target_path.call(t)
		var desired := (tgt - pos).normalized() * vel.length()
		var d_a := wrapf(desired.angle() - vel.angle(), -PI, PI)
		var max_step := MISSILE_TURN * dt
		var step := clampf(d_a, -max_step, max_step)
		vel = vel.rotated(step)
		pos += vel * dt
		t += dt
		if pos.distance_to(tgt) <= MISSILE_HIT_R:
			return {"hit": true, "t": t, "pos": pos}
	return {"hit": false, "t": t, "pos": pos}


func _test_missile_homing_hit() -> void:
	# Stationary target 250 px away — missile at speed 380 should easily hit
	# within MISSILE_TTL.
	var still := func(_t): return Vector2(250.0, 30.0)
	var vel := Vector2(MISSILE_SPEED, 0.0)
	var r := _simulate_missile(Vector2.ZERO, vel, still, MISSILE_TTL, 1.0 / 60.0)
	ok("missile hits stationary target within ttl", r["hit"])
	ok("hit time well below ttl", r["t"] < MISSILE_TTL)


func _test_missile_homing_miss_fast() -> void:
	# Target moving faster than missile speed in a perpendicular direction
	# from a starting offset behind the missile heading. Should expire ttl.
	var fast := func(t):
		# Starts off-axis and runs perpendicular at 1.2× missile speed
		return Vector2(50.0, -200.0) + Vector2(0, MISSILE_SPEED * 1.2 * t)
	var vel := Vector2(MISSILE_SPEED, 0.0)
	var r := _simulate_missile(Vector2.ZERO, vel, fast, MISSILE_TTL, 1.0 / 60.0)
	ok("missile cannot catch a target faster than it", not r["hit"])


# ---------------------------------------------------------------------------
# Torpedo flight — straight-line, no homing
# ---------------------------------------------------------------------------
func _test_torpedo_straight_flight() -> void:
	# Torpedo travels at 230 px/s for 3 s = 690 px range max
	var pos := Vector2.ZERO
	var vel := Vector2(230.0, 0.0)
	var dt := 1.0 / 60.0
	var t := 0.0
	while t < 3.0:
		pos += vel * dt
		t += dt
	# Loop accumulates floating-point drift in t — accept ±5 px on a 690 px range
	approx("torpedo travels ≈690 px in 3 s", pos.x, 690.0, 5.0)
	approx("torpedo y unchanged (no homing)", pos.y, 0.0)


# ---------------------------------------------------------------------------
# Wing dryness — at least one weapon must be able to fire
# ---------------------------------------------------------------------------
func _wing_is_dry(unit: Dictionary, weapons: Array) -> bool:
	if weapons.is_empty():
		return false
	for w: Dictionary in weapons:
		if _weapon_can_fire(unit, w):
			return false
	return true


func _test_wing_dryness() -> void:
	# Heavy Fighter: 2 cannons (front + rear) drain ammo, missile drains missiles
	var hf_weapons := [
		{"ordnance": "ammo"},
		{"ordnance": "missile"},
		{"ordnance": "ammo"},   # rear turret
	]
	ok("HF with full stores not dry",
		not _wing_is_dry({"ammo": 24, "missiles": 10, "torpedoes": 0}, hf_weapons))
	ok("HF missiles only — not dry (cannon still fires)",
		not _wing_is_dry({"ammo": 0, "missiles": 4, "torpedoes": 0}, hf_weapons))
	ok("HF ammo only — not dry (cannons still fire)",
		not _wing_is_dry({"ammo": 5, "missiles": 0, "torpedoes": 0}, hf_weapons))
	ok("HF fully dry",
		_wing_is_dry({"ammo": 0, "missiles": 0, "torpedoes": 0}, hf_weapons))
	# Bomber: heavy cannon (ammo) + torpedo + rear turret (ammo)
	var bomber_weapons := [
		{"ordnance": "ammo"},
		{"ordnance": "torpedo"},
		{"ordnance": "ammo"},
	]
	ok("Bomber with torps only — still has cannons (would also be dry of ammo == 0)",
		not _wing_is_dry({"ammo": 24, "missiles": 0, "torpedoes": 6}, bomber_weapons))
	ok("Bomber dry of ammo and torps",
		_wing_is_dry({"ammo": 0, "missiles": 0, "torpedoes": 0}, bomber_weapons))
	ok("Shuttle (no weapons) never dry",
		not _wing_is_dry({"ammo": 0, "missiles": 0, "torpedoes": 0}, []))
	# Capital wing: ordnance "none", never dry
	var cap_weapons := [{"ordnance": "none"}, {"ordnance": "none"}]
	ok("Capital wing never dry",
		not _wing_is_dry({"ammo": 0, "missiles": 0, "torpedoes": 0}, cap_weapons))


# ---------------------------------------------------------------------------
# Per-type WING_ORDNANCE / weapon-table consistency check
# Each weapon's ordnance counter must be carried by the wing in non-zero
# quantity (or be "none"). Catches a class of typos in WEAPONS_TABLE entries
# vs WING_ORDNANCE.
# ---------------------------------------------------------------------------
const WING_ORDNANCE := {
	"SCOUT":         [4,  12,  0],
	"FIGHTER":       [8,  20,  0],
	"HEAVY_FIGHTER": [10, 24,  0],
	"BOMBER":        [0,  16,  6],
	"GUNSHIP":       [0,  48,  0],
	"SHUTTLE":       [0,   0,  0],
	"RECON":         [6,  14,  0],
	"FRIGATE":       [0,   0,  0],
	"DESTROYER":     [0,   0,  0],
	"CRUISER":       [0,   0,  0],
}

# Drains expected per wing-type, derived from the rework's WEAPONS_TABLE.
const WING_DRAINS := {
	"SCOUT":         ["ammo", "missile"],
	"FIGHTER":       ["ammo", "missile"],
	"HEAVY_FIGHTER": ["ammo", "missile", "ammo"],
	"BOMBER":        ["ammo", "torpedo", "ammo"],
	"GUNSHIP":       ["ammo", "ammo", "ammo", "ammo"],
	"SHUTTLE":       [],
	"RECON":         ["ammo", "missile"],
	"FRIGATE":       ["none", "none"],
	"DESTROYER":     ["none", "none", "none", "none"],
	"CRUISER":       ["none", "none", "none", "none", "none", "none"],
}


func _test_wing_ordnance_consistency() -> void:
	for wt: String in WING_ORDNANCE.keys():
		var ord: Array = WING_ORDNANCE[wt]
		var drains: Array = WING_DRAINS[wt]
		for d: String in drains:
			match d:
				"missile":
					ok("%s carries missiles for missile weapon" % wt, ord[0] > 0)
				"ammo":
					ok("%s carries ammo for cannon" % wt, ord[1] > 0)
				"torpedo":
					ok("%s carries torpedoes for torpedo weapon" % wt, ord[2] > 0)
				"none":
					# Capital — no counter required
					pass


# ---------------------------------------------------------------------------
# Capital blind-spot test — Frigate fore (45° half) + aft (45° half) leaves
# broadside (~90° each side) blind.
# ---------------------------------------------------------------------------
func _test_capital_blind_spot() -> void:
	var s := Vector2(0, 0)
	# Frigate fore turret: arc_center 0, half ARC_BROAD (45°)
	# Aft turret: arc_center PI, half ARC_BROAD
	var dead_starboard := Vector2(0, 100)   # +y direction with facing 0 = right side
	ok("frigate fore can't hit dead-starboard",
		not _in_arc(0.0, s, dead_starboard, 0.0, ARC_BROAD))
	ok("frigate aft can't hit dead-starboard",
		not _in_arc(0.0, s, dead_starboard, PI, ARC_BROAD))
	# But Cruiser broadside (arc_center PI/2, half ARC_BROAD) covers it
	ok("cruiser starboard turret hits dead-starboard",
		_in_arc(0.0, s, dead_starboard, PI / 2.0, ARC_BROAD))
	# Destroyer fore = ARC_QUARTER (30° half = 60° total cone).
	# 25° off-axis is inside the cone, 35° is outside.
	var off_25 := Vector2(cos(deg_to_rad(25.0)), sin(deg_to_rad(25.0))) * 100.0
	ok("destroyer fore (30° half) covers 25° off-axis",
		_in_arc(0.0, s, off_25, 0.0, ARC_QUARTER))
	var off_35 := Vector2(cos(deg_to_rad(35.0)), sin(deg_to_rad(35.0))) * 100.0
	ok("destroyer fore (30° half) does NOT cover 35° off-axis",
		not _in_arc(0.0, s, off_35, 0.0, ARC_QUARTER))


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
