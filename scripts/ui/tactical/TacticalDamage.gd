extends RefCounted

# Resolve hits, damage modifiers, death and the resulting campaign losses.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")
const TUnit = TV.TUnit
const Weapons = preload("res://scripts/data/Weapons.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


# Returns the damage-bias multiplier appropriate to the target's class.
func _bias_for_target(w: Dictionary, target: TUnit) -> float:
	if tv._targeting._is_capital_target(target):
		return float(w.get("bias_capital", 1.0))
	# Wing-class (small craft) target
	if target.is_wing:
		return float(w.get("bias_fighter", 1.0))
	return 1.0


func _skill_mult(attacker: TUnit) -> float:
	var wd: WingData = tv._wing_data_for(attacker)
	if wd != null and wd.pilot and wd.pilot.is_available():
		return wd.pilot.skill_level / 3.0
	return 1.0


# Roll damage given attacker stats, weapon multipliers, and a defender.
# Defense is *not* a damage subtractor — it gates hit chance only (cannons miss
# more, missiles/torpedoes "dodge" at impact). Once a hit is registered, the
# damage rolled here lands in full.
func _roll_damage(attacker: TUnit, w: Dictionary, defender: TUnit, roll_key: int) -> float:
	var dmul: float = float(w.get("damage_mul", 1.0))
	# Cruiser Siege Mode boosts every damage roll while anchored.
	if attacker.siege_until > tv._mission_time:
		dmul *= Balance.CAP_SIEGE_DAMAGE_MUL
	# Player Carrier Auto-Broadside — beam cannons hit harder while anchored.
	if tv._tc_move._broadside_buff_active(attacker, w):
		dmul *= Balance.BROADSIDE_DAMAGE_MUL
	var bias: float = _bias_for_target(w, defender)
	# Deterministic roll (multiplayer Phase 1, Agent #3) — replaces global randf().
	# roll_key is built by the caller from already-synchronized state (tick + ids)
	# so every lockstep peer rolls the same value; preserves the variable-damage feel.
	var roll: float = SimRand.randf_key(roll_key)
	var att_roll: float = roll * attacker.attack_power * _skill_mult(attacker) * dmul * bias
	if attacker.traits != null:   # HOOK outgoing_damage
		return attacker.traits.outgoing_damage(tv, attacker, w, defender,
			att_roll * Balance.DAMAGE_SCALE)
	return att_roll * Balance.DAMAGE_SCALE


func _apply_cannon_damage(attacker: TUnit, w: Dictionary, defender: TUnit) -> void:
	var muzzle := tv._weapons._hardpoint_world(attacker, w)
	# Per-shot accuracy roll. Cannons only — missiles/torpedoes do their own
	# proximity + evasion roll in _advance_projectiles. The defender's defense
	# stat (= evasion) subtracts from base hit chance scaled by EVASION_SCALE,
	# so small / agile targets are harder to hit and capitals are easy. VETERAN
	# pilot perk lifts the base. Floor + ceiling preserve residual randomness.
	var evasion: float = defender.defense
	if attacker.traits != null:   # HOOK target_evasion
		evasion = attacker.traits.target_evasion(tv, attacker, w, defender, evasion)
	var hit_chance: float = clampf(
		Balance.CANNON_HIT_BASE + attacker.cannon_hit_bonus - evasion * Balance.EVASION_SCALE,
		Balance.CANNON_HIT_MIN, Balance.CANNON_HIT_MAX
	)
	# Deterministic per-shot rolls (multiplayer Phase 1, Agent #3). Key on already-
	# synchronized state: sim tick, attacker id, hardpoint index, defender id. The
	# hardpoint index disambiguates simultaneous shots from one attacker the same
	# tick; per-purpose salts keep hit / miss-jitter / crit on independent streams.
	# _hp_index matches the dict by IDENTITY. (Array.find compares Dictionaries
	# by content, so two identical twin mounts used to share one index and roll
	# identical hits and damage.)
	var hp_index: int = tv._weapons._hp_index(attacker, w)
	var base_key: int = SimRand.mix([tv._sim_tick, attacker.id, hp_index, defender.id])
	if not SimRand.chance(SimRand.mix([base_key, TV._SALT_CANNON_HIT]), hit_chance):
		# Miss — tracer flies past the target along the muzzle→target vector,
		# overshooting by CANNON_MISS_OVERSHOOT with a small lateral jitter so
		# the near-miss reads visually. No damage, no flash, no hit sound.
		var dir: Vector2 = defender.position - muzzle
		var dist: float = dir.length()
		var fwd: Vector2 = (dir / dist) if dist > 0.001 else Vector2.RIGHT
		var perp: Vector2 = Vector2(-fwd.y, fwd.x)
		var lateral: float = SimRand.randf_range_key(
			SimRand.mix([base_key, TV._SALT_CANNON_MISS]),
			-Balance.CANNON_MISS_LATERAL, Balance.CANNON_MISS_LATERAL)
		var miss_to: Vector2 = muzzle + fwd * (dist * Balance.CANNON_MISS_OVERSHOOT) + perp * lateral
		tv._effects.cannon_tracer(attacker, w, muzzle, miss_to)
		return
	# Hit — roll damage, draw tracer to target, apply.
	var dmg := _roll_damage(attacker, w, defender, SimRand.mix([base_key, TV._SALT_CANNON_DMG]))
	# ACE_PILOT perk — flat crit chance on cannon hits.
	if attacker.perk_ace_pilot and dmg > 0.001 \
			and SimRand.chance(SimRand.mix([base_key, TV._SALT_ACE_CRIT]), Weapons.ACE_CRIT_CHANCE):
		dmg *= Weapons.ACE_CRIT_BONUS
	tv._effects.cannon_tracer(attacker, w, muzzle, defender.position)
	if dmg > 0.001:
		_apply_damage(attacker, defender, dmg)


# `kind` is the weapon kind that landed the hit ("cannon" / "missile" /
# "torpedo") — read only by the incoming_damage faction hook.
func _apply_damage(attacker: TUnit, defender: TUnit, dmg: float,
		kind: String = "cannon") -> void:
	# HUNTER perk — +30% damage when the target is a capital ship.
	if attacker.perk_hunter and tv._targeting._is_capital_target(defender):
		dmg *= 1.30
	# VETERAN_CREW (capital captain perk) — first hit each mission deals 0.
	if defender.perk_veteran_crew and not defender.perk_veteran_crew_used:
		defender.perk_veteran_crew_used = true
		dmg = 0.0
	# Per-defender incoming damage scalar (e.g. fortified DEFEND station).
	dmg *= defender.hull_damage_mul
	# RELIEVE pre-arrival shield (Mechanism A): allied NPC capitals take reduced
	# damage until the carrier reaches the relief, so the wounded line (esp. the
	# 25%-hull critical ally) survives the short approach instead of evaporating
	# on the first frame. Lifts the instant relief is reached.
	if defender.is_npc_capital and not tv._relieve_relief_reached \
			and tv._mission and tv._mission.mission_type == MissionData.MissionType.RELIEVE:
		dmg *= Balance.RELIEVE_PRE_ARRIVAL_DR
	if defender.traits != null:   # HOOK incoming_damage
		dmg = defender.traits.incoming_damage(tv, attacker, defender, dmg, kind)
	defender.hull -= dmg
	# Any hit counts as being under fire, also one a shield or VETERAN_CREW
	# absorbed in full: CARRIER_JUMP_FIRE_GRACE must not let a shielded carrier
	# jump out while it is being shot.
	defender.last_damaged_mission_time = tv._mission_time
	tv._effects.flashes.append({"pos": defender.position, "ttl": 0.28})
	if defender.is_carrier and defender.team == 0:
		tv._effects.carrier_hit_flash = maxf(tv._effects.carrier_hit_flash, 0.45)
		SoundManager.combat_hit()
	# Enemy Frigate Phantom Veil — passive hull trigger. When a live enemy
	# frigate's hull first crosses below PHANTOM_VEIL_THRESHOLD, cloak it for
	# a survival reflex / re-engage window. Once per life — phantom_veil_used
	# latches forever after.
	if defender.team == 1 and defender.unit_type == "frigate" \
			and not defender.phantom_veil_used \
			and defender.hull > 0.0 and defender.hull < Balance.PHANTOM_VEIL_THRESHOLD:
		_trigger_phantom_veil(defender)
	# STRIKE primary escape threshold — when the primary's hull first crosses
	# below STRIKE_ESCAPE_HULL, it breaks contact and sprints for the far edge.
	# Latched on strike_runner so it only triggers once per mission; the
	# WITHDRAWING posture sets strike_runner at spawn so this is a no-op for
	# that case (the WITHDRAW fail boundary in _check_mission handles a clean
	# escape from full hull). REPAIRING resets speed to its class default since
	# the posture had pinned it to 0.
	if defender.team == 1 and defender.is_primary_target \
			and not defender.strike_runner \
			and tv._mission and tv._mission.mission_type == MissionData.MissionType.STRIKE \
			and defender.hull > 0.0 and defender.hull < Balance.STRIKE_ESCAPE_HULL:
		_trigger_strike_escape(defender)
	if defender.hull <= 0.0:
		defender.hull = 0.0
		attacker.kills += 1
		tv._effects._spawn_explosion(defender)
		if attacker.traits != null:   # HOOK on_kill
			attacker.traits.on_kill(tv, attacker, defender)
		if defender.traits != null:   # HOOK on_death
			defender.traits.on_death(tv, defender, attacker)
		# INTERCEPT: count probes killed forward (deep half of the map) — gates
		# the tier-3 reinforcement bonus toward forward-deploying, not camping.
		if defender.team == 1 and tv._mission \
				and tv._mission.mission_type == MissionData.MissionType.INTERCEPT \
				and defender.position.x > TV.WORLD_W * 0.5:
			tv._intercept_forward_kills += 1
		if defender.team == 1 and Balance._ENEMY_TYPE_TO_CLASS.has(defender.unit_type):
			var k: String = Balance._ENEMY_TYPE_TO_CLASS[defender.unit_type]
			tv._enemy_killed_by_class[k] = int(tv._enemy_killed_by_class[k]) + 1
			# Stream the same one-class delta to the current sector (Part 4).
			tv._pending_war_kills[k] = int(tv._pending_war_kills.get(k, 0)) + 1
		elif defender.is_npc_capital and Balance._ENEMY_TYPE_TO_CLASS.has(defender.unit_type):
			# Same lowercase keys (frigate / destroyer / cruiser / carrier)
			# regardless of team — sector friendly_fleet uses the same schema.
			var k: String = Balance._ENEMY_TYPE_TO_CLASS[defender.unit_type]
			tv._friendly_killed_by_class[k] = int(tv._friendly_killed_by_class[k]) + 1
			# Stream the same one-class delta to the current sector (Part 4).
			tv._pending_war_losses[k] = int(tv._pending_war_losses.get(k, 0)) + 1
		# Carrier-class enemy down: any wings still in its hangar burn with it.
		if defender.team == 1 and Balance.ENEMY_HANGAR_COMPOSITION.has(defender.unit_type):
			for child: TUnit in tv._units.values():
				if child.team == 1 and child.is_wing \
						and child.parent_id == defender.id and child.docked \
						and child.hull > 0.0:
					child.hull = 0.0
					tv._effects._spawn_explosion(child)
					if child.traits != null:   # HOOK on_death
						child.traits.on_death(tv, child, attacker)
		print("[Tactical] %s destroyed (team %d, primary=%s)" % [
			defender.unit_type, defender.team,
			str(defender.is_primary_target)
		])


# Enemy Frigate Phantom Veil — passive once-per-life cloak triggered when the
# frigate's hull crosses PHANTOM_VEIL_THRESHOLD downward. Reuses cloak_until /
# speed_mul so the existing visibility / target-acquisition / homing-lock-drop
# / drawing hooks all light up automatically — see _update_visibility,
# _pick_enemy_wing_target, _find_target_for_weapon, _advance_projectiles, and
# _draw_unit. Speed boost expiry is folded into the existing dive-expiry guard
# at the top of _process (any unit whose speed_mul > 1.0 with a cloak_until in
# the past has its speed_mul cleared).
func _trigger_phantom_veil(u: TUnit) -> void:
	u.phantom_veil_used   = true
	u.cloak_until         = tv._mission_time + Balance.PHANTOM_VEIL_DURATION
	u.cloak_decloak_until = 0.0
	u.speed_mul           = Balance.PHANTOM_VEIL_SPEED_MUL
	# Re-use dive_until as the speed_mul reset deadline. The top-of-_process
	# guard clears speed_mul whenever _mission_time catches up to dive_until,
	# so this cleanly expires the boost when the cloak does.
	u.dive_until          = u.cloak_until
	tv._notif("PHANTOM VEIL — FRIGATE CLOAKED", 2.0)
	SoundManager.wave_alarm()


# STRIKE primary breakaway — triggered by _apply_damage when the primary's
# hull first crosses below STRIKE_ESCAPE_HULL. Latches strike_runner so the
# AI override in _move_enemy steers the primary at strike_jump_out instead of
# engaging. Restores a non-zero base speed (the REPAIRING posture had pinned
# it to 0) by re-reading ENEMY_STATS, then stamps the WITHDRAW speed buff.
func _trigger_strike_escape(u: TUnit) -> void:
	u.strike_runner = true
	u.strike_crippled = true
	# Re-seed speed from ENEMY_STATS so a previously-anchored REPAIRING primary
	# can move again. Posture-set fields like strike_jump_out are already
	# initialised at spawn.
	var stats: Array = tv._factions._npc_stats(u.unit_type, u.faction, "cruiser")
	u.speed = float(stats[0])
	u.speed_mul = Balance.STRIKE_WITHDRAW_SPEED_MUL
	# Ensure the runner exit point sits dead ahead on the far edge regardless
	# of how far the primary has drifted from spawn. y-clamp keeps it inside
	# the world so steering is sane.
	u.strike_jump_out = Vector2(TV.WORLD_W - Balance.STRIKE_JUMP_OUT_X,
		clampf(u.position.y, 285.0, TV.WORLD_H - 285.0))
	tv._notif("PRIMARY BREAKING CONTACT — INTERCEPT", 2.5)
	SoundManager.wave_alarm()


func _apply_projectile_impact(p: Dictionary, defender: TUnit) -> void:
	# Deterministic damage-roll key (Agent #3) — projectile id + target id keyed
	# on the impact tick, so the impact damage matches across lockstep peers.
	var dmg_key: int = SimRand.mix([
		tv._sim_tick, int(p.get("pid", 0)), defender.id, TV._SALT_PROJ_DMG])
	var attacker_id: int = int(p["attacker_id"])
	if not (attacker_id in tv._units):
		# Attacker died mid-flight — still resolve, but skill_mult will be 1.0
		var fake := TUnit.new()
		fake.attack_power = 1.0
		fake.team = int(p["team"])
		_apply_damage(fake, defender, _roll_damage_synthetic(p, defender, dmg_key),
			String(p["kind"]))
		return
	var attacker: TUnit = tv._units[attacker_id]
	# Synthesize a weapon dict for the bias/dmul lookup
	var fake_w := {
		"damage_mul": float(p["damage_mul"]),
		"bias_capital": float(p["bias_capital"]),
		"bias_fighter": float(p["bias_fighter"]),
		"kind": String(p["kind"]),
	}
	var dmg := _roll_damage(attacker, fake_w, defender, dmg_key)
	if dmg > 0.001:
		_apply_damage(attacker, defender, dmg, String(p["kind"]))


func _roll_damage_synthetic(p: Dictionary, defender: TUnit, roll_key: int) -> float:
	# Fallback when the attacker no longer exists. Use stored multipliers
	# against a baseline 1.0 attack_power so something still gets applied.
	var dmul: float = float(p["damage_mul"])
	var bias: float = 1.0
	var capital_target := defender.is_carrier or defender.is_station \
		or defender.unit_type in [
			"carrier", "support_carrier", "cruiser", "destroyer", "frigate"
		]
	if capital_target:
		bias = float(p["bias_capital"])
	elif defender.is_wing:
		bias = float(p["bias_fighter"])
	# Deterministic roll (Agent #3) — same projectile-keyed stream as the live path.
	var att_roll: float = SimRand.randf_key(roll_key) * 1.0 * dmul * bias
	return att_roll * Balance.DAMAGE_SCALE
