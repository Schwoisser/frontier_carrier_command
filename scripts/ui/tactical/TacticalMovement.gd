extends RefCounted

# TacticalMovement — extracted from TacticalView.gd (pure structural move).
# All sim state stays on the view; this helper reads and writes it through
# `tv`. Code is moved verbatim apart from the tv. / TV. prefixes, so RNG draw
# order, iteration order and float expression order are unchanged.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


func _move_friendly(unit: TV.TUnit, delta: float) -> void:
	if unit.is_carrier:
		tv._move_carrier(unit, delta)
	elif unit.is_wing:
		# Wings fly as flights of N: leader (craft_idx == 0) runs the order
		# state machine; followers (craft_idx > 0) fly formation around the
		# leader and engage opportunistically. Capitals stay craft_idx == 0
		# and route through _move_wing unchanged.
		if unit.craft_idx > 0:
			tv._move_follower(unit, delta)
		else:
			_move_wing(unit, delta)
	elif unit.is_npc_capital:
		tv._move_npc_capital(unit, delta)
	elif unit.unit_type == "transport":
		# _carrier_for, not _carrier_id: the latter is the LOCAL player's carrier
		# and differs per client, so steering by it would diverge the transport's
		# path between peers. Resolves to the one carrier in single-player.
		var t_carrier: TV.TUnit = tv._carrier_for(unit)
		if t_carrier != null:
			tv._steer_toward(unit, t_carrier.position, delta)
	elif unit.is_escort_target and unit.hull > 0.0:
		tv._steer_toward(unit, unit.destination, delta)
		# ESCORT_RESUPPLY convoy — each transport in _resupply_transport_ids
		# self-jumps out on arrival. Single ESCORT mission still resolves via
		# _check_mission's distance test on _escort_id (legacy behaviour).
		if unit.id in tv._resupply_transport_ids \
				and unit.position.distance_to(unit.destination) < 70.0:
			_resupply_transport_delivered(unit)


func _move_wing(wing: TV.TUnit, delta: float) -> void:
	if wing.docked:
		return
	# Gunship passive Flak Cloud — order-agnostic trigger. Saturation conditions
	# (enemy swarm or inbound missile) can fire any frame, not only when a
	# threat is being engaged. Ticking here covers ESCORT idle and PATROL.
	if wing.unit_type == "GUNSHIP":
		tv._try_passive_flak_cloud(wing)
	# Fighter passive Split-S — wing-level reflex. Trigger evaluates on the
	# leader (charges live there); on fire, the speed/turn boost and the
	# missile-lock break stamp on every craft so the flight breaks together.
	if wing.unit_type == "FIGHTER":
		tv._try_passive_split_s(wing, delta)
	# Scout passive ping triggers — first-contact, RECON arrival, retreat.
	# Order-agnostic for first-contact (always tick); the RECON-specific
	# triggers gate on order inside the helper.
	if wing.unit_type == "SCOUT":
		tv._try_passive_scout_ping(wing)
	# Hull-based RTB (player small craft only — capitals don't dock, enemies
	# have their own RTB ladder in _move_enemy_wing). Mean-hull read across
	# living craft matches the wings-panel HP bar, so the trigger fires when
	# the player can see the bar dip into red.
	if wing.craft_idx == 0 \
			and not wing.ai_controlled \
			and not tv._is_capital(wing) \
			and wing.order != TV.WingOrder.RECALL:
		var crew := tv._wing_craft(wing.wing_idx, wing.team)
		if not crew.is_empty():
			var hull_sum := 0.0
			for c: TV.TUnit in crew:
				hull_sum += c.hull
			if hull_sum / float(crew.size()) <= Balance.PLAYER_WING_RTB_HULL:
				tv._commands._assign_order(wing, TV.WingOrder.RECALL)
				tv._feedback._notif("%s — DAMAGED, RTB" % tv._hull_label(wing), 3.0)
	match wing.order:
		TV.WingOrder.ESCORT:
			var carrier: TV.TUnit = tv._carrier_for(wing)
			if carrier != null:
				var threat: TV.TUnit = tv._sensors._nearest_enemy_to_carrier(carrier, Balance.ESCORT_THREAT_RANGE)
				if wing.unit_type == "GUNSHIP":
					# Anchored Screen — orbit the protectee at SCREEN_ORBIT_RADIUS
					# even when a threat exists. Omni cannons fire from the orbit
					# arc; the flak passive handles burst defence. Falls through
					# to standard pursuit only when no protectee is in range.
					var protectee: TV.TUnit = tv._gunship_protectee(wing)
					if protectee != null:
						wing.patrol_angle = fmod(
							wing.patrol_angle + delta * 0.9, TAU
						)
						var orbit_dest: Vector2 = protectee.position + Vector2(
							cos(wing.patrol_angle), sin(wing.patrol_angle)
						) * Balance.GUNSHIP_SCREEN_ORBIT_RADIUS
						tv._steer_toward(wing, orbit_dest, delta)
						return
					if threat != null:
						tv._engage_target(wing, threat, delta)
						return
				if threat != null:
					tv._engage_target(wing, threat, delta)
				elif wing.unit_type == "FRIGATE":
					# Picket — slot ahead of the carrier on the threat vector
					# instead of trailing behind. AA screen meets the threat
					# before it reaches the slow strikers / carrier.
					var dest_p: Vector2 = tv._frigate_picket_dest(carrier)
					if wing.position.distance_to(dest_p) > 15.0:
						tv._steer_toward(wing, dest_p, delta)
					else:
						wing.facing = tv._rotate_toward(wing.facing,
							(dest_p - carrier.position).angle(),
							wing.turn_rate * delta)
				else:
					var slot_offset := Vector2(
						-90.0 - wing.wing_idx * 30.0,
						(wing.wing_idx - 1.5) * 65.0
					)
					var dest := carrier.position + slot_offset
					if wing.position.distance_to(dest) > 15.0:
						tv._steer_toward(wing, dest, delta)
					else:
						wing.facing = tv._rotate_toward(wing.facing, carrier.facing,
							wing.turn_rate * delta)

		TV.WingOrder.ATTACK:
			var tgt := tv._tc_combat._attack_pick_target(wing)
			if tgt:
				tv._engage_target(wing, tgt, delta)
			else:
				# No visible target — head to nearest last-known position
				var lk := tv._sensors._nearest_last_known_pos(wing.position, wing.team,
					Balance.ATTACK_PREFER_TYPES)
				if lk == Vector2.ZERO:
					lk = tv._sensors._nearest_last_known_pos(wing.position, wing.team, [])
				if lk != Vector2.ZERO:
					if wing.position.distance_to(lk) > 80.0:
						tv._steer_toward(wing, lk, delta)
					else:
						# Arrived at last-known — orbit/search
						wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.6, TAU)
						tv._steer_toward(wing,
							lk + Vector2(cos(wing.patrol_angle), sin(wing.patrol_angle)) * 140.0,
							delta)

		TV.WingOrder.STRIKE:
			var tgt_id := wing.strike_target_id if wing.strike_target_id != -1 else tv._primary_id
			if tgt_id in tv._units and (tv._units[tgt_id] as TV.TUnit).hull > 0.0:
				if tv._vis_set_for(wing.team).has(tgt_id):
					tv._engage_target(wing, tv._units[tgt_id], delta)
				elif tv._last_known_for(wing.team).has(tgt_id):
					# Target in fog — head to last known position
					var lk_pos: Vector2 = tv._last_known_for(wing.team)[tgt_id]["pos"] as Vector2
					if wing.position.distance_to(lk_pos) > 80.0:
						tv._steer_toward(wing, lk_pos, delta)
					else:
						# At last-known, orbit/search until target reappears
						wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.6, TAU)
						tv._steer_toward(wing,
							lk_pos + Vector2(cos(wing.patrol_angle), sin(wing.patrol_angle)) * 140.0,
							delta)
				else:
					# Never seen — hold position where the order was issued.
					wing.order = TV.WingOrder.PATROL
					wing.patrol_center = wing.position
			else:
				wing.strike_target_id = -1
				wing.order = TV.WingOrder.PATROL
				wing.patrol_center = wing.position

		TV.WingOrder.PATROL:
			# Lazy orbit around current patrol center (set at order assignment)
			wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.6, TAU)
			var dest := wing.patrol_center + Vector2(
				cos(wing.patrol_angle), sin(wing.patrol_angle)
			) * 180.0
			tv._steer_toward(wing, dest, delta)

		TV.WingOrder.RECON:
			# Wide sweep; Scout / Stealth Fighter both retreat when a spotted
			# enemy gets too close — the RECON order is the safe-distance
			# sweep, and both airframes were documented as honoring it.
			wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.4, TAU)
			var sweep_dest := wing.patrol_center + Vector2(
				cos(wing.patrol_angle), sin(wing.patrol_angle)
			) * 400.0
			tv._steer_toward(wing, sweep_dest, delta)
			if wing.unit_type == "RECON" or wing.unit_type == "SCOUT":
				for eid: int in tv._visible_enemy_ids:
					if not (eid in tv._units):
						continue
					var enemy: TV.TUnit = tv._units[eid]
					if enemy.hull > 0.0 and wing.position.distance_to(enemy.position) < Balance.SCOUT_SAFE_DIST:
						var away := (wing.position - enemy.position).normalized()
						tv._steer_toward(wing, wing.position + away * 300.0, delta)
						break

		TV.WingOrder.WAYPOINT:
			if wing.waypoints.is_empty():
				wing.order = TV.WingOrder.PATROL
				wing.patrol_center = wing.position
			else:
				var wp_target: Vector2 = wing.waypoints[0]
				if wing.position.distance_to(wp_target) < 18.0:
					wing.waypoints.pop_front()
					if wing.waypoints.is_empty():
						wing.order = TV.WingOrder.PATROL
						wing.patrol_center = wing.position
				else:
					tv._steer_toward(wing, wp_target, delta)

		TV.WingOrder.RECALL:
			var carrier: TV.TUnit = tv._carrier_for(wing)
			if carrier != null:
				if wing.position.distance_to(carrier.position) < 40.0:
					var damage := 1.0 - wing.hull
					wing.docked      = true
					wing.dock_timer  = tv._factions._dock_time(wing, damage)
					wing.dock_total  = wing.dock_timer
					wing.repair_rate = damage / wing.dock_timer if wing.dock_timer > 0.0 else 0.0
					tv._logistics._consume_carrier_ammo_on_dock(wing)
					print("[Tactical] Wing %s RTB — docked, %.0fs rearm." % [wing.unit_type, wing.dock_timer])
				else:
					tv._steer_toward(wing, carrier.position, delta)


# Despawn an enemy transport that reached its jump-out point. Counts as an
# escape (one less kill toward the LOGISTIC_STRIKE objective). Spawns a
# jump-out flash so the player sees the convoy slipping through.
func _logistic_transport_escape(transport: TV.TUnit) -> void:
	tv._effects._jump_in(transport.position)   # reuse the jump flash visual
	tv._logistic_escaped += 1
	tv._logistic_transport_ids.erase(transport.id)
	# Hand the primary-target ring to the next live transport, if any.
	if transport.is_primary_target:
		transport.is_primary_target = false
		for tid in tv._logistic_transport_ids:
			if tid in tv._units and (tv._units[tid] as TV.TUnit).hull > 0.0:
				(tv._units[tid] as TV.TUnit).is_primary_target = true
				tv._primary_id = tid
				break
	tv._units.erase(transport.id)
	tv._feedback._notif("CONVOY ELEMENT JUMPED OUT", 2.5)


# Resolve a LOGISTIC_STRIKE mission once every transport is gone (destroyed or
# escaped). `destroyed_real` is the count of NON-DECOY transports the player
# actually killed — decoys (archetype 2) don't count toward the tally.
#
# Outcome tier ladder (also surfaced in docs/mission-types.md
# #7 and consumed by _finish for score / debit / missions_succeeded):
#   3 — every real transport destroyed → 2-tick debit, full score + 20% bonus
#   2 — 2 real transports destroyed    → 1-tick debit, full score
#   1 — 1 real transport destroyed     → no debit, half score, no mission credit
#   0 — none destroyed                 → no debit, no score, fail
func _resolve_logistic_strike(destroyed_real: int) -> void:
	var tier: int = clampi(destroyed_real, 0, 3)
	if tv._mission:
		tv._mission.outcome_tier = tier
	match tier:
		3:
			tv._missions._end_mission("CONVOY ANNIHILATED", true)
		2:
			tv._missions._end_mission("CONVOY MAULED", true)
		1:
			tv._missions._end_mission("CONVOY ESCAPED — PARTIAL HIT", false)
		_:
			tv._missions._end_mission("CONVOY ESCAPED", false)


# Despawn a friendly resupply transport that reached its destination jump
# point. Counts as one delivered transport toward the ESCORT_RESUPPLY tier.
# Mirrors _logistic_transport_escape — jump flash, hand-off the primary tag
# to the next live transport so the HUD keeps tracking the spearhead.
func _resupply_transport_delivered(transport: TV.TUnit) -> void:
	tv._effects._jump_in(transport.position)   # reuse jump flash visual
	tv._resupply_delivered += 1
	tv._resupply_transport_ids.erase(transport.id)
	if transport.id == tv._escort_id:
		tv._escort_id = -1
		for tid in tv._resupply_transport_ids:
			if tid in tv._units and (tv._units[tid] as TV.TUnit).hull > 0.0:
				tv._escort_id = tid
				break
	tv._units.erase(transport.id)
	tv._feedback._notif("CONVOY ELEMENT DELIVERED", 2.5)
