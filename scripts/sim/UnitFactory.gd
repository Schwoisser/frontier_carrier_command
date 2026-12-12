class_name UnitFactory
extends RefCounted

# ---------------------------------------------------------------------------
# UnitFactory — stat tables, weapon population and perk application
# (RefactorPlan Phase 4, step 6).
#
#     const UnitFactory = preload("res://scripts/sim/UnitFactory.gd")
#
# Everything a TUnit needs stamped on it at spawn time: which stat line its
# (faction, hull) resolves to, the weapons array built from the hardpoint
# table, the armory variant overlay, frame mods, pilot perks and ability
# charges. TacticalView keeps one-line forwarders of every name below, so
# call sites and the faction/test suites that reach them are unchanged.
#
# PURE BY CONTRACT. Not one function here takes a `view`, reads a view member
# or touches the scene tree — the view-dependent halves (resolving a WingData
# from the roster, the faction `on_spawn` / `on_weapons` / `dock_time` hooks,
# the `_cloak_revealers` / `_active_factions` counters, `_ai_tuning`) stay on
# TacticalView and hand this module plain data. That is what makes it
# testable standalone, which is what TestUnitFactory does.
#
# DETERMINISM. `apply_enemy_wing_perks` and `roll_tier_count` consume a
# CALLER-SUPPLIED RandomNumberGenerator in sequence, and the number and order
# of draws off it is sim state (the enemy hangar threads one RNG through a
# fixed spawn call order). Do not reorder a condition, short-circuit past a
# draw, or "tidy" a branch in either of them.
# ---------------------------------------------------------------------------

const Weapons = preload("res://scripts/data/Weapons.gd")
const Factions = preload("res://scripts/data/Factions.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")
const TUnit = preload("res://scripts/sim/TUnit.gd")



# ---------------------------------------------------------------------------
# Unit stat tables
#   ENEMY_STATS [speed, attack_power, defense, attack_range,
#                detect_range, patrol_radius, accel, turn_rate]
#   WING_STATS  [speed, attack_power_base, defense, attack_range,
#                accel, turn_rate, detect_range]
# accel  — units/s² that velocity ramps toward facing*speed
# turn_rate — radians/s cap on |Δfacing| per second
# detect_range — fog-of-war reveal radius (also drives ESCORT/ATTACK spotting)
# ---------------------------------------------------------------------------
const ENEMY_STATS := {
	# defense = evasion (0–1). Bigger silhouette → lower value (easier to hit).
	# Capital classes mirror player WING_STATS for the matching airframe — see
	# docs/combat-units.md § Enemy Capitals (parity by class; asymmetry comes from
	# captain perks / lack of player-only abilities, not stat tiers).
	"carrier":         [ 14.0, 0.90, 0.05, 180.0,   0.0,  10.0,   8.0, 0.15 ],
	"support_carrier": [ 17.6, 0.65, 0.10, 200.0,   0.0,  60.0,  14.0, 0.20 ],
	"cruiser":         [ 32.0, 1.10, 0.08, 220.0, 500.0, 100.0,  22.0, 0.35 ],
	"destroyer":       [ 72.0, 0.72, 0.15, 175.0, 500.0, 220.0,  55.0, 0.55 ],
	"frigate":         [ 92.0, 0.55, 0.25, 155.0, 620.0, 350.0,  80.0, 0.90 ],
}
const WING_STATS := {
	# defense = evasion (0–1). Smaller / more agile → higher value (harder to hit).
	"SCOUT":         [260.0, 0.25, 0.65,  90.0, 800.0, 4.00, 1000.0 ],
	"FIGHTER":       [175.0, 0.55, 0.50, 120.0, 500.0, 3.70,  500.0 ],
	"HEAVY_FIGHTER": [145.0, 0.72, 0.40, 140.0, 380.0, 3.00,  500.0 ],
	"BOMBER":        [120.0, 1.30, 0.30, 105.0, 300.0, 2.00,  500.0 ],
	"GUNSHIP":       [100.0, 0.65, 0.32, 130.0, 220.0, 2.20,  500.0 ],
	"SHUTTLE":       [135.0, 0.10, 0.40,  60.0, 280.0, 2.50,  500.0 ],
	"RECON":         [270.0, 0.45, 0.60, 130.0, 720.0, 4.20,  800.0 ],
	"FRIGATE":       [ 92.0, 0.55, 0.25, 155.0,  80.0, 0.90,  620.0 ],
	"DESTROYER":     [ 72.0, 0.72, 0.15, 175.0,  55.0, 0.55,  500.0 ],
	"CRUISER":       [ 32.0, 1.10, 0.08, 220.0,  22.0, 0.35,  500.0 ],
}


# ---------------------------------------------------------------------------
# Faction stamping (specs/factions.md §4 "As built")
# ---------------------------------------------------------------------------


# Stamp a unit's faction and its hook handler. Call it before _populate_weapons:
# the hardpoint list is resolved by (faction, hull).
# Props (transports, depots, the station) set `faction` alone: they carry their
# side's faction for looks and the state hash, but no trait hook runs for them.
static func stamp_faction(u: TUnit, faction: int) -> void:
	u.faction = faction
	u.traits = FactionHulls.traits(faction)


# The faction an NPC unit of `team` flies — its side's, from the war state.
static func side_faction(team: int) -> int:
	return WarStateManager.side_faction(team)


# Federation WING_STATS line of a wing type, scaled for the faction.
static func wing_stats(type_key: String, faction: int) -> Array:
	return FactionHulls.wing_stats(faction, type_key,
		WING_STATS.get(type_key, WING_STATS["FIGHTER"]))


# Federation ENEMY_STATS line of an NPC hull, scaled for the faction.
static func npc_stats(unit_type: String, faction: int, fallback: String = "frigate") -> Array:
	return FactionHulls.npc_stats(faction, unit_type,
		ENEMY_STATS.get(unit_type, ENEMY_STATS[fallback]))


# A commander carrier's stats are Federation scalars set at the spawn site;
# scale them for its faction.
static func apply_carrier_faction_stats(u: TUnit) -> void:
	if u.traits == null:
		return
	var f: int = u.faction
	u.speed = FactionHulls.stat(f, "CARRIER", "speed", u.speed)
	u.accel = FactionHulls.stat(f, "CARRIER", "accel", u.accel)
	u.turn_rate = FactionHulls.stat(f, "CARRIER", "turn_rate", u.turn_rate)
	u.attack_power = FactionHulls.stat(f, "CARRIER", "attack_power", u.attack_power)
	u.defense = FactionHulls.stat(f, "CARRIER", "defense", u.defense)
	u.attack_range = FactionHulls.stat(f, "CARRIER", "attack_range", u.attack_range)
	u.detect_range = FactionHulls.stat(f, "CARRIER", "detect_range", u.detect_range)


# The data half of TacticalView._faction_spawned: hull points and cloak-reveal
# range from the unit's hull definition. The caller owns the traits == null
# early-out, the _cloak_revealers / _active_factions counters and the on_spawn
# hook, because those are view state.
static func setup_faction(u: TUnit) -> void:
	var role: String = FactionHulls.role_of(u.unit_type)
	u.hull_damage_mul /= FactionHulls.hull_mul(u.faction, role)
	u.cloak_reveal_range = FactionHulls.cloak_reveal_range(u.faction, role)


# The hull's type name for a notification or the inspect panel. Federation
# hulls keep the role key they always showed; other factions show their name.
static func hull_label(u: TUnit) -> String:
	if u.traits == null:
		return u.unit_type.to_upper()
	var role: String = FactionHulls.role_of(u.unit_type)
	if role == "":
		return u.unit_type.to_upper()
	return Factions.hull_name(u.faction, role).to_upper()


# ---------------------------------------------------------------------------
# Weapons
# ---------------------------------------------------------------------------


# Build a fresh weapons array from Weapons.WEAPONS_TABLE — duplicates the templates
# so each unit gets its own cooldown state.
static func make_weapons_for(table_key: String, faction: int = 0) -> Array:
	var entries: Array = FactionHulls.weapons(faction, table_key)
	var result: Array = []
	for e: Dictionary in entries:
		var w := e.duplicate()
		w["cd"] = 0.0
		if not w.has("damage_mul"):   w["damage_mul"]   = 1.0
		if not w.has("bias_capital"): w["bias_capital"] = 1.0
		if not w.has("bias_fighter"): w["bias_fighter"] = 1.0
		if not w.has("hp_x"):         w["hp_x"]         = 0.0
		if not w.has("hp_y"):         w["hp_y"]         = 0.0
		if not w.has("torpedo_turn_mul"): w["torpedo_turn_mul"] = 1.0
		result.append(w)
	return result


# Overlay variant multipliers on each hardpoint. weapon_choices[i] is the
# variant id chosen for hardpoint i; falls back to the stock variant when
# the slot is empty / the id no longer exists.
static func apply_weapon_variants(u: TUnit, wd: WingData) -> void:
	var slot_classes: Array = FactionHulls.slot_classes(u.faction, u.unit_type)
	if slot_classes.is_empty():
		return
	var choices: Array = wd.weapon_choices
	for i in u.weapons.size():
		if i >= slot_classes.size():
			break
		var slot_class: String = slot_classes[i]
		var variants: Array = Weapons.WEAPON_VARIANTS.get(slot_class, [])
		if variants.is_empty():
			continue
		var chosen_id: String = ""
		if i < choices.size():
			chosen_id = String(choices[i])
		var v: Dictionary = find_variant(variants, chosen_id)
		if v.is_empty():
			continue
		var w: Dictionary = u.weapons[i]
		w["range"]      = float(w["range"])      * float(v.get("range_mul",  1.0))
		w["cd_max"]     = float(w["cd_max"])     * float(v.get("cd_mul",     1.0))
		w["damage_mul"] = float(w["damage_mul"]) * float(v.get("damage_mul", 1.0))
		w["bias_capital"] = float(w["bias_capital"]) * float(v.get("bias_capital_mul", 1.0))
		w["bias_fighter"] = float(w["bias_fighter"]) * float(v.get("bias_fighter_mul", 1.0))
		w["torpedo_turn_mul"] = float(w.get("torpedo_turn_mul", 1.0)) * float(v.get("torpedo_turn_mul", 1.0))
		w["variant_id"] = String(v["id"])
		w["slot_class"] = slot_class


static func find_variant(variants: Array, vid: String) -> Dictionary:
	if vid == "":
		return variants[0]   # stock
	for v: Dictionary in variants:
		if String(v["id"]) == vid:
			return v
	return variants[0]


# Returns the longest range across all hardpoints, or 0 if the unit has none.
# Used to keep capital AI's attack_range honest (longest gun, not average).
static func max_weapon_range(u: TUnit) -> float:
	var r: float = 0.0
	for w in u.weapons:
		r = maxf(r, float(w.get("range", 0.0)))
	return r


# Reset every weapon's cooldown to 0 (called on wing relaunch).
static func reset_weapon_cooldowns(u: TUnit) -> void:
	for w: Dictionary in u.weapons:
		w["cd"] = 0.0


# ---------------------------------------------------------------------------
# Mods, perks and ability charges
# ---------------------------------------------------------------------------


# Apply frame mods (defense/speed/turn_rate/sensor/ammo/cooldowns). Called
# right after _populate_weapons in _spawn_wings so weapon cd_mul and ammo
# maxes layer cleanly on top of variant + base values. `wd` is resolved by
# the caller (the roster lookup is view state).
static func apply_wing_mods(u: TUnit, wd: WingData) -> void:
	for mod_id in wd.mods:
		match String(mod_id):
			"ARMOR_PLATING":
				u.defense *= 1.25
				u.speed   *= 0.90
			"AVIONICS":
				u.turn_rate    *= 1.20
				u.detect_range *= 1.15
			"AMMO_STORE":
				u.max_missiles  = int(round(u.max_missiles  * 1.30))
				u.max_ammo      = int(round(u.max_ammo      * 1.30))
				u.max_torpedoes = int(round(u.max_torpedoes * 1.30))
				u.missiles  = u.max_missiles
				u.ammo      = u.max_ammo
				u.torpedoes = u.max_torpedoes
			"AUTOLOADER":
				for w: Dictionary in u.weapons:
					w["cd_max"] = float(w["cd_max"]) * 0.75
			"TARGETING_AI":
				for w: Dictionary in u.weapons:
					w["bias_fighter"] = float(w["bias_fighter"]) * 1.20
			"ECM_SUITE":
				u.defense *= 1.15
			"THRUSTERS":
				u.speed   *= 1.20
				u.defense *= 0.90


# Bake pilot perks onto the TUnit so combat resolves can branch without
# touching GameManager every frame. Called after _apply_wing_mods.
static func apply_wing_perks(u: TUnit, wd: WingData) -> void:
	if wd.pilot == null:
		return
	for perk_id in wd.pilot.perks:
		match String(perk_id):
			"ACE_PILOT":    u.perk_ace_pilot    = true
			"DEAD_EYE":     u.perk_dead_eye     = true
			"TURN_FIGHTER":
				u.perk_turn_fighter = true
				u.turn_rate *= 1.25
			"HUNTER":       u.perk_hunter       = true
			"IRON_GUT":     u.perk_iron_gut     = true
			"VETERAN":
				u.perk_veteran      = true
				u.cannon_hit_bonus += 0.15


# Capital captain perks. Applied at spawn for capital wings (FRIGATE/DESTROYER/
# CRUISER) when the wing's pilot has is_captain=true. Routes through
# Weapons.CAPITAL_PERK_DEFS instead of PERK_DEFS.
static func apply_capital_perks(u: TUnit, wd: WingData) -> void:
	if wd.pilot == null:
		return
	for perk_id in wd.pilot.perks:
		match String(perk_id):
			"DAMAGE_CONTROL":  u.perk_damage_control = true
			"GUNNERY_OFFICER":
				for w: Dictionary in u.weapons:
					if String(w.get("kind", "")) == "cannon":
						w["damage_mul"] = float(w["damage_mul"]) * 1.10
			"SENSOR_OFFICER":  u.detect_range *= 1.25
			"CRASH_RELOAD":
				# +1 charge to the airframe's signature ability:
				# Frigate → Surge, Destroyer → Long Lance Salvo, Cruiser → Siege.
				match u.unit_type:
					"FRIGATE":   u.surge_charges += 1
					"DESTROYER": u.salvo_charges += 1
					"CRUISER":   u.siege_charges += 1
			"VETERAN_CREW":    u.perk_veteran_crew = true
			"STEADY_HAND":
				for w: Dictionary in u.weapons:
					w["range"] = float(w["range"]) * 1.20


# Initialise per-airframe signature-ability charge counters. Charges live on
# the wing leader (craft_idx == 0) only; followers stay at 0. The passive
# ability triggers resolve to the leader, and leader promotion on death does
# NOT copy charges — so the originally-loaded leader is the sole carrier of
# the wing's once-per-sortie ability.
static func init_ability_charges(u: TUnit, type_key: String) -> void:
	if u.craft_idx != 0:
		return
	match type_key:
		"SCOUT":          u.ping_charges  = 1
		"FIGHTER":        u.splits_charges = 1
		"HEAVY_FIGHTER":  u.dive_charges  = 1
		"BOMBER":         u.salvo_charges = 1
		"GUNSHIP":        u.flak_charges  = 1
		"RECON":          u.cloak_charges = 1
		"FRIGATE":        u.surge_charges = 1
		"DESTROYER":      u.salvo_charges = 1
		"CRUISER":        u.siege_charges = 1


# Tier-scaled perks for enemy carrier-launched small craft. supply_tier is
# the *player's* logistical strength (1–4); we invert it so a struggling
# player faces seasoned enemy wings, while a winning player faces conscripts.
#
#   tier 4 → no perks (stock)
#   tier 3 → 30% chance of 1 perk
#   tier 2 → 100% of 1 perk
#   tier 1 → 100% of 1 perk + 50% chance of a 2nd perk
#
# Eligible perks are passive combat hooks only — IRON_GUT (player-side wing-
# loss survival) and any once-per-mission player survivability are skipped.
# Airframe filtering: HUNTER goes preferentially to BOMBER / HEAVY_FIGHTER
# (the wings that actually attack capitals); DEAD_EYE is skipped on BOMBER
# (no missile rack); the rest apply to any small craft.
static func apply_enemy_wing_perks(u: TUnit, rng: RandomNumberGenerator,
		ai_tuning: Dictionary) -> void:
	if not u.is_wing or u.team != 1:
		return
	# Pull tier-driven knobs from the cached tuning dict (built once in _ready
	# from WarStateManager.supply_tier). Same ladder as before; centralising
	# the numbers means a future balance pass tweaks _enemy_ai_tuning() alone.
	var n_charges: int = roll_tier_count(ai_tuning.get("charge_grants", []), rng)
	for _i in n_charges:
		match u.unit_type:
			"FIGHTER":        u.splits_charges += 1
			"HEAVY_FIGHTER":  u.dive_charges   += 1
	var n_perks: int = roll_tier_count(ai_tuning.get("perk_grants", []), rng)
	if n_perks <= 0:
		return
	# Build the airframe-eligible perk pool. Capital-killer perks (HUNTER) are
	# only meaningful on wings that engage capitals; DEAD_EYE only on wings
	# with a missile rack.
	var has_missile := false
	for w: Dictionary in u.weapons:
		if String(w.get("kind", "")) == "missile":
			has_missile = true
			break
	var pool: Array[String] = ["ACE_PILOT", "TURN_FIGHTER", "VETERAN"]
	if has_missile:
		pool.append("DEAD_EYE")
	if u.unit_type == "BOMBER" or u.unit_type == "HEAVY_FIGHTER":
		pool.append("HUNTER")
	# Sample without replacement. pool is the working set we drain from.
	# Bake — mirror _apply_wing_perks so combat hooks treat enemy and player
	# wings uniformly. Same flag fields, same stat tweaks.
	for _i in n_perks:
		if pool.is_empty():
			break
		var idx := rng.randi_range(0, pool.size() - 1)
		var perk_id: String = pool[idx]
		pool.remove_at(idx)
		match perk_id:
			"ACE_PILOT":    u.perk_ace_pilot    = true
			"DEAD_EYE":     u.perk_dead_eye     = true
			"TURN_FIGHTER":
				u.perk_turn_fighter = true
				u.turn_rate *= 1.25
			"HUNTER":       u.perk_hunter       = true
			"VETERAN":
				u.perk_veteran      = true
				u.cannon_hit_bonus += 0.15


# Resolve a (base, bonus_chance, bonus_count) tuple from
# TacticalView._enemy_ai_tuning into a final integer count for this wing.
# Returns 0 for an empty / malformed tuple.
static func roll_tier_count(t: Array, rng: RandomNumberGenerator) -> int:
	if t.size() < 3:
		return 0
	var n: int = int(t[0])
	if rng.randf() < float(t[1]):
		n += int(t[2])
	return n
