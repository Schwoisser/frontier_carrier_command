extends RefCounted

# Death handling, mission losses and damage-triggered abilities.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


# Death half of _apply_damage, split out ahead of the CombatResolution
# extraction (RefactorPlan Phase 4 step 12). Everything here is war-ledger,
# mission-bookkeeping and FX — i.e. the half that must STAY on the view when
# the hull arithmetic moves into the module. The combat module calls this back
# through `view._on_unit_killed(...)`; it is never a module static.
# Preconditions (held by the single caller): defender.hull <= 0.0, and this
# runs exactly once per death.
func _on_unit_killed(attacker: TV.TUnit, defender: TV.TUnit) -> void:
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
		for child: TV.TUnit in tv._units.values():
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
func _trigger_phantom_veil(u: TV.TUnit) -> void:
	u.phantom_veil_used   = true
	u.cloak_until         = tv._mission_time + Balance.PHANTOM_VEIL_DURATION
	u.cloak_decloak_until = 0.0
	u.speed_mul           = Balance.PHANTOM_VEIL_SPEED_MUL
	# Re-use dive_until as the speed_mul reset deadline. The top-of-_process
	# guard clears speed_mul whenever _mission_time catches up to dive_until,
	# so this cleanly expires the boost when the cloak does.
	u.dive_until          = u.cloak_until
	tv._feedback._notif("PHANTOM VEIL — FRIGATE CLOAKED", 2.0)
	SoundManager.wave_alarm()


# STRIKE primary breakaway — triggered by _apply_damage when the primary's
# hull first crosses below STRIKE_ESCAPE_HULL. Latches strike_runner so the
# AI override in _move_enemy steers the primary at strike_jump_out instead of
# engaging. Restores a non-zero base speed (the REPAIRING posture had pinned
# it to 0) by re-reading ENEMY_STATS, then stamps the WITHDRAW speed buff.
func _trigger_strike_escape(u: TV.TUnit) -> void:
	u.strike_runner = true
	u.strike_crippled = true
	# Re-seed speed from ENEMY_STATS so a previously-anchored REPAIRING primary
	# can move again. Posture-set fields like strike_jump_out are already
	# initialised at spawn.
	var stats: Array = tv._npc_stats(u.unit_type, u.faction, "cruiser")
	u.speed = float(stats[0])
	u.speed_mul = Balance.STRIKE_WITHDRAW_SPEED_MUL
	# Ensure the runner exit point sits dead ahead on the far edge regardless
	# of how far the primary has drifted from spawn. y-clamp keeps it inside
	# the world so steering is sane.
	u.strike_jump_out = Vector2(TV.WORLD_W - Balance.STRIKE_JUMP_OUT_X,
		clampf(u.position.y, 285.0, TV.WORLD_H - 285.0))
	tv._feedback._notif("PRIMARY BREAKING CONTACT — INTERCEPT", 2.5)
	SoundManager.wave_alarm()
