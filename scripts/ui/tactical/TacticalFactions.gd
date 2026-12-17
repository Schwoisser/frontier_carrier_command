extends RefCounted

## Faction stamping, faction stat lookups, weapon/perk application and
## the co-op AI opponent fleet.
## Moved out of TacticalView.gd (pure structural refactor). All state stays
## on the view: this helper reads and writes it through `tv`.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


# ---------------------------------------------------------------------------
# Factions (specs/factions.md §4 "As built")
# ---------------------------------------------------------------------------

# Stamp a unit's faction and its hook handler. Call it before _populate_weapons:
# the hardpoint list is resolved by (faction, hull).
# Props (transports, depots, the station) set `faction` alone: they carry their
# side's faction for looks and the state hash, but no trait hook runs for them.
func _stamp_faction(u: TV.TUnit, faction: int) -> void:
	u.faction = faction
	u.traits = TV.FactionHulls.traits(faction)


# The faction an NPC unit of `team` flies — its side's, from the war state.
func _side_faction(team: int) -> int:
	return WarStateManager.side_faction(team)


# Federation WING_STATS line of a wing type, scaled for the faction.
func _wing_stats(type_key: String, faction: int) -> Array:
	return TV.FactionHulls.wing_stats(faction, type_key,
		Balance.WING_STATS.get(type_key, Balance.WING_STATS["FIGHTER"]))


# Federation ENEMY_STATS line of an NPC hull, scaled for the faction.
func _npc_stats(unit_type: String, faction: int, fallback: String = "frigate") -> Array:
	return TV.FactionHulls.npc_stats(faction, unit_type,
		Balance.ENEMY_STATS.get(unit_type, Balance.ENEMY_STATS[fallback]))


# A commander carrier's stats are Federation scalars set at the spawn site;
# scale them for its faction.
func _apply_carrier_faction_stats(u: TV.TUnit) -> void:
	if u.traits == null:
		return
	var f: int = u.faction
	u.speed = TV.FactionHulls.stat(f, "CARRIER", "speed", u.speed)
	u.accel = TV.FactionHulls.stat(f, "CARRIER", "accel", u.accel)
	u.turn_rate = TV.FactionHulls.stat(f, "CARRIER", "turn_rate", u.turn_rate)
	u.attack_power = TV.FactionHulls.stat(f, "CARRIER", "attack_power", u.attack_power)
	u.defense = TV.FactionHulls.stat(f, "CARRIER", "defense", u.defense)
	u.attack_range = TV.FactionHulls.stat(f, "CARRIER", "attack_range", u.attack_range)
	u.detect_range = TV.FactionHulls.stat(f, "CARRIER", "detect_range", u.detect_range)


# HOOK on_spawn. Finish a faction unit's spawn — hull points and cloak-reveal
# range from its hull definition, then the faction's on_spawn. Call it once the
# unit is fully set up. A Federation unit (traits == null) returns at once.
func _faction_spawned(u: TV.TUnit) -> void:
	if u.traits == null:
		return
	var role: String = TV.FactionHulls.role_of(u.unit_type)
	u.hull_damage_mul /= TV.FactionHulls.hull_mul(u.faction, role)
	u.cloak_reveal_range = TV.FactionHulls.cloak_reveal_range(u.faction, role)
	if u.cloak_reveal_range > 0.0:
		tv._cloak_revealers += 1
	if not tv._active_factions.has(u.faction):
		tv._active_factions.append(u.faction)
		tv._active_factions.sort()
	u.traits.on_spawn(tv, u)


# HOOK dock_time. Seconds a craft stays docked to rearm and repair `damage`
# (0..1 of hull). Its faction may change the time, and is told it docked.
func _dock_time(u: TV.TUnit, damage: float) -> float:
	var seconds: float = Balance.REARM_TIME + damage * Balance.REPAIR_TIME_SCALE
	if u.traits != null:
		seconds = u.traits.dock_time(tv, u, seconds)
	return seconds


# The hull's type name for a notification or the inspect panel. Federation
# hulls keep the role key they always showed; other factions show their name.
func _hull_label(u: TV.TUnit) -> String:
	if u.traits == null:
		return u.unit_type.to_upper()
	var role: String = TV.FactionHulls.role_of(u.unit_type)
	if role == "":
		return u.unit_type.to_upper()
	return TV.Factions.hull_name(u.faction, role).to_upper()


# Build a fresh weapons array from Weapons.WEAPONS_TABLE — duplicates the templates
# so each unit gets its own cooldown state.
func _make_weapons_for(table_key: String, faction: int = 0) -> Array:
	var entries: Array = TV.FactionHulls.weapons(faction, table_key)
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


func _populate_weapons(u: TV.TUnit) -> void:
	# A human-commanded carrier gets the player carrier loadout whichever SIDE it
	# is on (a PvP opponent flies the same hull as you), so this keys off control
	# rather than team. (Agent #5.)
	var key: String = "PLAYER_CARRIER" if (u.is_carrier and not u.ai_controlled) \
		else u.unit_type
	u.weapons = _make_weapons_for(key, u.faction)
	# Apply armory variant overrides for player wings only. Enemy wings use
	# the same airframes but always fly the stock loadout.
	var wv: WingData = tv._wing_data_for(u)
	if wv != null:
		_apply_weapon_variants(u, wv)
	if u.traits != null:
		u.traits.on_weapons(tv, u)


# Overlay variant multipliers on each hardpoint. weapon_choices[i] is the
# variant id chosen for hardpoint i; falls back to the stock variant when
# the slot is empty / the id no longer exists.
func _apply_weapon_variants(u: TV.TUnit, wd: WingData) -> void:
	var slot_classes: Array = TV.FactionHulls.slot_classes(u.faction, u.unit_type)
	if slot_classes.is_empty():
		return
	var choices: Array = wd.weapon_choices
	for i in u.weapons.size():
		if i >= slot_classes.size():
			break
		var slot_class: String = slot_classes[i]
		var variants: Array = TV.Weapons.WEAPON_VARIANTS.get(slot_class, [])
		if variants.is_empty():
			continue
		var chosen_id: String = ""
		if i < choices.size():
			chosen_id = String(choices[i])
		var v: Dictionary = _find_variant(variants, chosen_id)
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


func _find_variant(variants: Array, vid: String) -> Dictionary:
	if vid == "":
		return variants[0]   # stock
	for v: Dictionary in variants:
		if String(v["id"]) == vid:
			return v
	return variants[0]


# Apply frame mods (defense/speed/turn_rate/sensor/ammo/cooldowns). Called
# right after _populate_weapons in _spawn_wings so weapon cd_mul and ammo
# maxes layer cleanly on top of variant + base values.
func _apply_wing_mods(u: TV.TUnit) -> void:
	var wd: WingData = tv._wing_data_for(u)
	if wd == null:
		return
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
func _apply_wing_perks(u: TV.TUnit) -> void:
	var wd: WingData = tv._wing_data_for(u)
	if wd == null or wd.pilot == null:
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
func _apply_enemy_wing_perks(u: TV.TUnit, rng: RandomNumberGenerator) -> void:
	if not u.is_wing or u.team != 1:
		return
	# Pull tier-driven knobs from the cached tuning dict (built once in _ready
	# from WarStateManager.supply_tier). Same ladder as before; centralising
	# the numbers means a future balance pass tweaks _enemy_ai_tuning() alone.
	var n_charges: int = _roll_tier_count(tv._ai_tuning.get("charge_grants", []), rng)
	for _i in n_charges:
		match u.unit_type:
			"FIGHTER":        u.splits_charges += 1
			"HEAVY_FIGHTER":  u.dive_charges   += 1
	var n_perks: int = _roll_tier_count(tv._ai_tuning.get("perk_grants", []), rng)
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


# Tier→tuning. Centralises every numeric knob that varies with the player's
# supply_tier so a balance pass dials a single function. Today only the
# charge-grant and perk-grant ladders are tier-driven; other tier-invariant
# numbers (Split-S cooldown, RTB thresholds, focus cadence) stay as named
# global consts. Each tier-varying entry is encoded as a length-3 array:
#   [base_count, bonus_chance, bonus_count]
# Total granted = base_count + (1 if randf() < bonus_chance else 0) * bonus_count.
# This collapses the prior 4-arm `match` into data + one roll helper.
# ---------------------------------------------------------------------------
# Co-op AI opponent (Agent #7)
# ---------------------------------------------------------------------------
# In co-op the humans share team 0 and an AI commands team 1. There is no
# "AI player" sending commands over the wire: every enemy decision is already a
# pure function of sim state (the determinism sweep removed the last global RNG
# from the enemy paths), so each client computes the identical AI locally and the
# lockstep barrier only ever carries HUMAN input. That is the whole reason the
# enemy AI had to be made deterministic first.


func _coop_difficulty() -> int:
	return clampi(NetManager.coop_difficulty, 0, Balance.COOP_DIFFICULTY_TIER.size() - 1)


# Which enemy-crew tier drives _ai_tuning. Co-op reads the lobby difficulty;
# single-player and PvP keep the campaign's supply-tier ladder.
func _enemy_tuning_tier() -> int:
	if NetManager.is_coop():
		return Balance.COOP_DIFFICULTY_TIER[_coop_difficulty()]
	return WarStateManager.supply_tier


# Build the AI's opposing fleet for a co-op match. Mirrors the human deployment:
# the AI stages on the team-1 side (right corridor) with its capitals spread down
# the same Y band the players occupy on the left, so both sides see a line
# forming across the map rather than a scatter.
func _spawn_coop_ai_fleet() -> void:
	var humans: int = maxi(1, tv._spawner._peers_on_team(0).size())
	var size_mul: float = Balance.COOP_DIFFICULTY_SIZE[_coop_difficulty()]
	var rng := tv._sector_rng(31)

	# Carriers first — they anchor the line and own the hangars.
	var carriers: int = 2 if humans >= Balance.COOP_SECOND_CARRIER_AT else 1
	var ax: float = TV.WORLD_W - 1415.0
	var span: float = TV.WORLD_H * 0.60
	var placed: int = 0
	var total: int = carriers
	for cls: String in Balance.COOP_FLEET_PER_HUMAN:
		total += int(round(float(Balance.COOP_FLEET_PER_HUMAN[cls]) * float(humans) * size_mul))

	var primary_set := false
	for i in carriers:
		var frac: float = 0.5 if carriers == 1 else float(i) / float(carriers - 1)
		var pos := Vector2(ax, TV.WORLD_H * 0.5 + (frac - 0.5) * span * 0.5)
		var u := tv._spawner._new_enemy("carrier", pos, rng)
		tv._spawner._make_aggressive(u)
		if not primary_set:
			u.is_primary_target = true
			tv._primary_id = u.id
			primary_set = true
		placed += 1

	# Escorts — laid out on a shallow arc behind the carrier line so the AI
	# advances as a formation instead of a column.
	for cls: String in Balance.COOP_FLEET_PER_HUMAN:
		var n: int = int(round(float(Balance.COOP_FLEET_PER_HUMAN[cls]) * float(humans) * size_mul))
		for i in n:
			var frac: float = float(placed) / float(maxi(1, total - 1))
			var pos := Vector2(
				ax + rng.randf_range(300.0, 1400.0),
				TV.WORLD_H * 0.5 + (frac - 0.5) * span)
			var u := tv._spawner._new_enemy(cls, tv._clamp_world(pos), rng)
			tv._spawner._make_aggressive(u)
			placed += 1

	tv._coop_ai_deployed = placed > 0
	tv._notif("HOSTILE FLEET DETECTED — %d CONTACTS" % placed, 4.0)


# Any AI-commanded capital still flying on the hostile side? Small craft don't
# count — a hangar full of fighters outliving its carrier is a mop-up, not a
# reason to keep the match running.
func _any_ai_capital_alive() -> bool:
	for u: TV.TUnit in tv._units.values():
		if not u.ai_controlled or u.team == 0 or u.hull <= 0.0:
			continue
		if u.is_wing:
			continue
		if tv._is_capital(u) or u.is_carrier:
			return true
	return false


func _enemy_ai_tuning(tier: int) -> Dictionary:
	# supply_tier 4 (player winning) → conscripts; tier 1 (player losing) →
	# seasoned veterans. tier defaults to 2 if WarStateManager returns 0/garbage.
	var t: int = clampi(tier, 1, 4)
	# (base, bonus_chance, bonus_count): tier 4 stock; tier 3 30% chance of 1;
	# tier 2 always 1; tier 1 always 1 plus 50% chance of a 2nd.
	var grants_ladder: Dictionary = {
		4: [0, 0.0, 0],
		3: [0, 0.30, 1],
		2: [1, 0.0, 0],
		1: [1, 0.50, 1],
	}
	return {
		"tier":          t,
		"charge_grants": grants_ladder[t],
		"perk_grants":   grants_ladder[t],
	}


# Resolve a (base, bonus_chance, bonus_count) tuple from _enemy_ai_tuning into
# a final integer count for this wing. Returns 0 for an empty / malformed tuple.
func _roll_tier_count(t: Array, rng: RandomNumberGenerator) -> int:
	if t.size() < 3:
		return 0
	var n: int = int(t[0])
	if rng.randf() < float(t[1]):
		n += int(t[2])
	return n


# Capital captain perks. Applied at spawn for capital wings (FRIGATE/DESTROYER/
# CRUISER) when the wing's pilot has is_captain=true. Routes through
# Weapons.CAPITAL_PERK_DEFS instead of PERK_DEFS.
func _apply_capital_perks(u: TV.TUnit, wd: WingData) -> void:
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


# Reset every weapon's cooldown to 0 (called on wing relaunch).
func _reset_weapon_cooldowns(u: TV.TUnit) -> void:
	for w: Dictionary in u.weapons:
		w["cd"] = 0.0
