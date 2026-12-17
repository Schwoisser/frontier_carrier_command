extends RefCounted

## Faction stamping, faction stat lookups, weapon/perk application and
## the co-op AI opponent fleet.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


# HOOK on_spawn. Finish a faction unit's spawn — hull points and cloak-reveal
# range from its hull definition, then the faction's on_spawn. Call it once the
# unit is fully set up. A Federation unit (traits == null) returns at once.
# The two counters and the hook are view state; the stamping is UnitFactory's.
func _faction_spawned(u: TV.TUnit) -> void:
	if u.traits == null:
		return
	TV.UnitFactory.setup_faction(u)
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


func _populate_weapons(u: TV.TUnit) -> void:
	# A human-commanded carrier gets the player carrier loadout whichever SIDE it
	# is on (a PvP opponent flies the same hull as you), so this keys off control
	# rather than team. (Agent #5.)
	var key: String = "PLAYER_CARRIER" if (u.is_carrier and not u.ai_controlled) \
		else u.unit_type
	u.weapons = tv._make_weapons_for(key, u.faction)
	# Apply armory variant overrides for player wings only. Enemy wings use
	# the same airframes but always fly the stock loadout.
	var wv: WingData = tv._wing_data_for(u)
	if wv != null:
		tv._apply_weapon_variants(u, wv)
	if u.traits != null:
		u.traits.on_weapons(tv, u)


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
	tv._feedback._notif("HOSTILE FLEET DETECTED — %d CONTACTS" % placed, 4.0)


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
