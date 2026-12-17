extends RefCounted

# TacticalMovement — extracted from TacticalView.gd (pure structural move).
# All sim state stays on the view; this helper reads and writes it through
# `tv`. Code is moved verbatim apart from the tv. / TV. prefixes, so RNG draw
# order, iteration order and float expression order are unchanged.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")
const TUnit = TV.TUnit

var tv: TV


func _init(view: TV) -> void:
	tv = view


func tick_movement(delta: float) -> void:
	tv._profiler.begin("ai_friendly")
	for unit: TUnit in tv._units.values():
		if unit.hull <= 0.0 or unit.docked or unit.team != 0:
			continue
		_move_friendly(unit, delta)
		unit.push_trail()
	tv._profiler.finish("ai_friendly")

	tv._profiler.begin("ai_enemy")
	for unit: TUnit in tv._units.values():
		if unit.hull <= 0.0 or unit.docked or unit.team != 1:
			continue
		if unit.ai_controlled:
			_move_enemy(unit, delta)
		else:
			_move_friendly(unit, delta)
		unit.push_trail()
	tv._profiler.finish("ai_enemy")


func _move_friendly(unit: TUnit, delta: float) -> void:
	if unit.is_carrier:
		_move_carrier(unit, delta)
	elif unit.is_wing:
		# Wings fly as flights of N: leader (craft_idx == 0) runs the order
		# state machine; followers (craft_idx > 0) fly formation around the
		# leader and engage opportunistically. Capitals stay craft_idx == 0
		# and route through _move_wing unchanged.
		if unit.craft_idx > 0:
			tv._tc_combat._move_follower(unit, delta)
		else:
			_move_wing(unit, delta)
	elif unit.is_npc_capital:
		_move_npc_capital(unit, delta)
	elif unit.unit_type == "transport":
		# _carrier_for, not _carrier_id: the latter is the LOCAL player's carrier
		# and differs per client, so steering by it would diverge the transport's
		# path between peers. Resolves to the one carrier in single-player.
		var t_carrier: TUnit = tv._carrier_for(unit)
		if t_carrier != null:
			tv._tc_combat._steer_toward(unit, t_carrier.position, delta)
	elif unit.is_escort_target and unit.hull > 0.0:
		tv._tc_combat._steer_toward(unit, unit.destination, delta)
		# ESCORT_RESUPPLY convoy — each transport in _resupply_transport_ids
		# self-jumps out on arrival. Single ESCORT mission still resolves via
		# _check_mission's distance test on _escort_id (legacy behaviour).
		if unit.id in tv._resupply_transport_ids \
				and unit.position.distance_to(unit.destination) < 70.0:
			_resupply_transport_delivered(unit)


# Unified capital-ship state machine. `enemy_team` selects which team to
# target — team 0 for enemy capitals (RECON hunters, BATTLE attackers,
# routine patrols) and team 1 for friendly NPC capitals (BATTLE
# defenders). Handles patrol / hunt / advance / pursue / attack with
# graceful target re-acquisition when the current target dies or docks.
# Hull-weighted centroid of team-0 units inside `radius` of `from`. Returns
# Vector2.INF if no qualifying unit was found. Used by the Fleet Carrier's
# Standoff Drift so its drift vector reflects the densest threat mass, not
# just the nearest single blip.
func _player_cluster_centroid(from: Vector2, radius: float) -> Vector2:
	# Bucket-narrow to team-0 candidates inside `radius`; the helper already
	# applies hull/dock filters and the radius distance check.
	var sum := Vector2.ZERO
	var weight := 0.0
	for u: TUnit in tv._sensors._bucket_unit_candidates(from, 0, radius):
		var w := maxf(0.05, u.hull)
		sum += u.position * w
		weight += w
	if weight <= 0.0:
		return Vector2.INF
	return sum / weight


# Fleet Carrier Standoff Drift — orient fore toward the hull-weighted centroid
# of team-0 units inside CARRIER_DRIFT_TRIGGER_RANGE and drift directly away
# from it. Returns true if drift took over the tick (caller should skip the
# default state machine), false to fall back to the standard patrol/pursue.
func _carrier_standoff_drift(unit: TUnit, delta: float) -> bool:
	# Carriers crawl (≤14 px/s); recomputing the player-cluster centroid every
	# frame is wasteful when the result barely moves. Cache for 0.2 s.
	var centroid: Vector2
	if unit.pcc_cache_until > tv._mission_time:
		centroid = unit.pcc_cache_value
	else:
		centroid = _player_cluster_centroid(
			unit.position, Balance.CARRIER_DRIFT_TRIGGER_RANGE
		)
		unit.pcc_cache_value = centroid
		unit.pcc_cache_until = tv._mission_time + 0.2
	if centroid == Vector2.INF:
		return false
	var to_threat := centroid - unit.position
	var dist := to_threat.length()
	if dist < 0.001:
		return false
	# Face fore toward the cluster — keeps the strongest forward arc on the
	# axis of pressure and rotates the diagonal blind spots off it.
	var face_desired := to_threat.angle()
	unit.facing = tv._tc_combat._rotate_toward(unit.facing, face_desired, unit.turn_rate * delta)
	# Drift directly away from the cluster. Inside CARRIER_DRIFT_MIN_DIST push
	# at full speed; beyond that, ease off to half so the carrier doesn't
	# disengage entirely from the brawl it just oriented on.
	var away := -to_threat / dist
	var push_mul := 1.0 if dist < Balance.CARRIER_DRIFT_MIN_DIST else 0.5
	var desired_v := away * unit.speed * push_mul
	var dv := desired_v - unit.velocity
	var max_dv := unit.accel * delta
	if dv.length() > max_dv:
		dv = dv.normalized() * max_dv
	unit.velocity += dv
	unit.position += unit.velocity * delta
	# Suppress the fall-through state machine; the carrier is committed to
	# drift until the cluster leaves the trigger ring.
	unit.ai_state = "patrol"
	unit.target_id = -1
	return true


func _capital_ai_step(unit: TUnit, delta: float, enemy_team: int) -> void:
	if unit.speed < 1.0:
		var idle_tgt := tv._sensors.nearest_in_range(unit.position, enemy_team, unit.attack_range * 2.0)
		if idle_tgt:
			var desired := (idle_tgt.position - unit.position).angle()
			unit.facing = tv._tc_combat._rotate_toward(unit.facing, desired, unit.turn_rate * delta)
		return

	# Fleet Carrier — Standoff Drift. Orient fore toward the hull-weighted
	# centroid of player units inside CARRIER_DRIFT_TRIGGER_RANGE, then drift
	# directly away from it. Falls back to the standard state machine when
	# nothing is close enough to threaten arc geometry.
	if unit.unit_type == "carrier" and enemy_team == 0:
		if _carrier_standoff_drift(unit, delta):
			return

	match unit.ai_state:
		"probe":
			# INTERCEPT-only: head for the waypoint stamped on `destination`,
			# ignore the player unless one wanders into detect_range. If a
			# friendly is detected, flip aggressive so the probe defends itself
			# (and keeps engaging if it survives — won't fall back to "probe").
			# Reaching the waypoint counts as an escape and despawns the unit.
			tv._tc_combat._steer_toward(unit, unit.destination, delta)
			if unit.position.distance_to(unit.destination) < Balance.INTERCEPT_ESCAPE_DIST:
				tv._mission_spawns._intercept_frigate_escape(unit)
				return
			var seen := tv._sensors.nearest_in_range(unit.position, enemy_team, unit.detect_range)
			if seen:
				tv._spawner._make_aggressive(unit)
				unit.target_id = seen.id
				unit.ai_state = "pursue"

		"patrol":
			unit.patrol_angle = fmod(unit.patrol_angle + delta * (unit.speed / 3000.0), TAU)
			var dest := unit.patrol_center + Vector2(
				cos(unit.patrol_angle), sin(unit.patrol_angle)
			) * unit.patrol_radius
			tv._tc_combat._steer_toward(unit, dest, delta)
			var tgt := tv._sensors.nearest_in_range(unit.position, enemy_team, unit.detect_range)
			if tgt:
				unit.ai_state = "pursue"
				unit.target_id = tgt.id

		"ambush":
			# SWEEP nebula ambush — destroyer hides in a gas cloud and orbits
			# its anchor (patrol_center is the nebula's centre). Detect range
			# is already halved by NEBULA_SENSOR_MULT for any in-cloud check
			# in _update_visibility, so the ambusher only acquires once a
			# friendly closes inside that compressed bubble. Once acquired,
			# flips to the standard aggressive state machine.
			unit.patrol_angle = fmod(unit.patrol_angle + delta * (unit.speed / 4000.0), TAU)
			var lurk_dest := unit.patrol_center + Vector2(
				cos(unit.patrol_angle), sin(unit.patrol_angle)
			) * unit.patrol_radius
			tv._tc_combat._steer_toward(unit, lurk_dest, delta)
			# Acquire at a felt range (floor ≥ SWEEP_AMBUSH_ACQUIRE), not knife
			# distance, so the spring reads on the 8x map and survives large
			# per-frame steps under time-acceleration.
			var acq := maxf(unit.detect_range, Balance.SWEEP_AMBUSH_ACQUIRE)
			var seen := tv._sensors.nearest_in_range(unit.position, enemy_team, acq)
			if seen:
				# Spring the whole nest at once: wake every co-nebula ambusher so
				# the trap reads as one dramatic beat, not a staggered trickle.
				tv._mission_spawns._wake_co_nebula_ambushers(unit, seen.id)

		"hunt":
			# Repath every SEARCH_REPATH_INTERVAL toward the nearest opposing
			# unit. Waypoint is committed between repaths so a fast wing can't
			# outrun a constantly-recomputed search vector.
			if unit.search_repath_timer <= 0.0:
				var closest := tv._sensors._nearest_team_unit(unit.position, enemy_team)
				unit.search_waypoint = closest.position if closest else tv._missions._scan_nodes_centroid()
				unit.search_repath_timer = Balance.SEARCH_REPATH_INTERVAL
			unit.search_repath_timer -= delta
			tv._tc_combat._steer_toward(unit, unit.search_waypoint, delta)
			var seen := tv._sensors.nearest_in_range(unit.position, enemy_team, unit.detect_range)
			if seen:
				unit.ai_state = "pursue"
				unit.target_id = seen.id

		"advance":
			# Close the distance toward the nearest opposing unit, no range
			# cap. Flips to pursue once a target enters detect range.
			var seen := tv._sensors.nearest_in_range(unit.position, enemy_team, unit.detect_range)
			if seen:
				unit.ai_state = "pursue"
				unit.target_id = seen.id
			else:
				var tgt := tv._sensors._nearest_team_unit(unit.position, enemy_team)
				if tgt:
					tv._tc_combat._steer_toward(unit, tgt.position, delta)

		"pursue":
			var tgt: TUnit = tv._units.get(unit.target_id) as TUnit
			if tgt == null or tgt.hull <= 0.0 or tgt.docked:
				var nxt := tv._sensors.nearest_in_range(unit.position, enemy_team, unit.detect_range)
				if nxt == null:
					unit.ai_state = "advance" if unit.is_aggressive else "patrol"
					unit.target_id = -1
				else:
					unit.target_id = nxt.id
				return
			var dist := unit.position.distance_to(tgt.position)
			if dist <= unit.attack_range * 0.85:
				unit.ai_state = "attack"
			elif dist > unit.detect_range * 1.6:
				unit.ai_state = "advance" if unit.is_aggressive else "patrol"
				unit.target_id = -1
			else:
				tv._tc_combat._steer_toward(unit, tgt.position, delta)

		"attack":
			var tgt: TUnit = tv._units.get(unit.target_id) as TUnit
			if tgt == null or tgt.hull <= 0.0 or tgt.docked:
				var nxt := tv._sensors.nearest_in_range(unit.position, enemy_team, unit.detect_range)
				if nxt == null:
					unit.ai_state = "advance" if unit.is_aggressive else "patrol"
					unit.target_id = -1
				else:
					unit.target_id = nxt.id
					unit.ai_state = "pursue"
				return
			var dist := unit.position.distance_to(tgt.position)
			if dist > unit.attack_range * 1.15:
				unit.ai_state = "pursue"
			else:
				var side := 1.0 if (unit.id % 2 == 0) else -1.0
				tv._tc_combat._steer_toward(unit, tv._tc_combat._pursuit_aim_point(unit, tgt, side), delta)


# Friendly NPC capitals (BATTLE) — target team 1.
func _move_npc_capital(unit: TUnit, delta: float) -> void:
	_capital_ai_step(unit, delta, 1)


# True when the weapon's arc_center is within ~3° of port (-π/2) or starboard
# (+π/2). Used by the broadside-buff hooks to single out the two beam cannons
# without depending on their array index, which differs by hull class.
func _is_broadside_slot(w: Dictionary) -> bool:
	var ac: float = float(w.get("arc_center", 0.0))
	return absf(absf(ac) - PI / 2.0) < 0.05


# True iff the attacker is the player carrier mid-broadside-posture and the
# weapon being evaluated is one of its beam slots. Mirrors the Cruiser siege
# conditional pattern used at the firing/range/damage sites.
func _broadside_buff_active(attacker: TUnit, w: Dictionary) -> bool:
	# Player-commanded carriers only — which in PvP includes a human carrier on
	# team 1, so this gates on control rather than side (Agent #5).
	if attacker.ai_controlled or not attacker.is_carrier:
		return false
	if attacker.broadside_until <= tv._mission_time:
		return false
	return _is_broadside_slot(w)


# Locate the heaviest enemy capital inside BROADSIDE_TRIGGER_RANGE that the
# carrier can actually fight (visible to the player team via fog). Ties break
# closest-first. Returns null if nothing qualifies.
func _carrier_broadside_threat(carrier: TUnit) -> TUnit:
	# Cache for 0.2 s — carrier velocity ≤14 px/s vs 720 px envelope. If the
	# cached threat dies / docks / leaves visibility we drop it and refresh.
	if carrier.bs_threat_cache_until > tv._mission_time:
		var cached_id := carrier.bs_threat_cache_id
		if cached_id == -1:
			return null
		var cached: TUnit = tv._units.get(cached_id)
		if cached != null and cached.hull > 0.0 and not cached.docked \
				and tv._vis_set_for(carrier.team).has(cached_id):
			return cached
		# stale — fall through and rescan
	# Bucket-narrow on cache miss — team-1 candidates inside
	# BROADSIDE_TRIGGER_RANGE. The helper applies hull/dock + radius checks; we
	# keep the capital-class + fog (`_visible_enemy_ids`) filters here.
	var best: TUnit = null
	var best_score := INF
	# Side-relative (a team-1 human or bot carrier broadsides team-0 capitals).
	var seen: Dictionary = tv._vis_set_for(carrier.team)
	var foe_team: int = 1 if carrier.team == 0 else 0
	for u: TUnit in tv._sensors._bucket_unit_candidates(carrier.position, foe_team, Balance.BROADSIDE_TRIGGER_RANGE):
		if not tv._is_capital(u):
			continue
		if not seen.has(u.id):
			continue
		var d2 := carrier.position.distance_squared_to(u.position)
		# Heaviest first, then nearest. Class weights mirror the bomber's
		# capital-preference table: carrier 1 (best target), frigate 5.
		var w_class := 5
		match u.unit_type:
			"carrier":         w_class = 1
			"support_carrier": w_class = 2
			"cruiser":         w_class = 3
			"destroyer":       w_class = 4
			"frigate":         w_class = 5
		var score := float(w_class) * 1e6 + d2
		if score < best_score:
			best_score = score
			best = u
	carrier.bs_threat_cache_id = best.id if best != null else -1
	carrier.bs_threat_cache_until = tv._mission_time + 0.2
	return best


# Auto-Broadside posture — when the carrier is anchored and a heavy enemy
# capital sits in the broadside envelope, rotate to put the threat on the
# closer beam (port or starboard) and renew `broadside_until`. Returns true
# if the broadside heading override took the tick (caller should skip the
# default coast-to-stop), false to fall back to the default behaviour.
func _try_carrier_broadside(carrier: TUnit, delta: float) -> bool:
	var threat := _carrier_broadside_threat(carrier)
	if threat == null:
		carrier.broadside_target_id = -1
		return false
	carrier.broadside_target_id = threat.id
	carrier.broadside_until = tv._mission_time + Balance.BROADSIDE_RENEW_TTL
	# Pick the closer beam — whichever side requires less rotation. desired
	# heading puts the threat at +PI/2 (starboard) or -PI/2 (port) in carrier-
	# local space, i.e. carrier's facing is perpendicular to the threat axis.
	var to_threat := (threat.position - carrier.position).angle()
	var port_face := wrapf(to_threat + PI / 2.0, -PI, PI)
	var stbd_face := wrapf(to_threat - PI / 2.0, -PI, PI)
	var err_p := absf(wrapf(port_face - carrier.facing, -PI, PI))
	var err_s := absf(wrapf(stbd_face - carrier.facing, -PI, PI))
	var desired := port_face if err_p <= err_s else stbd_face
	carrier.facing = tv._tc_combat._rotate_toward(carrier.facing, desired, carrier.turn_rate * delta)
	# Hold position — broadside posture is anchored. Coast to a stop the same
	# way the no-waypoint default does.
	carrier.velocity = carrier.velocity.move_toward(Vector2.ZERO, carrier.accel * delta)
	carrier.position += carrier.velocity * delta
	return true


# Auto-PD-Curtain trigger scan. Counts inbound enemy missiles and torpedoes
# whose target is the carrier and that sit inside PD_BUBBLE_TRIGGER_RANGE.
# Once the threshold is crossed, consumes a charge and stamps the bubble.
func _try_carrier_pd_curtain(carrier: TUnit) -> void:
	if carrier.pd_bubble_charges <= 0:
		return
	if carrier.pd_bubble_until > tv._mission_time:
		return
	if tv._projectiles.is_empty():
		return
	var trigger_r2 := Balance.PD_BUBBLE_TRIGGER_RANGE * Balance.PD_BUBBLE_TRIGGER_RANGE
	var missiles := 0
	var torps := 0
	for p: Dictionary in tv._ordnance._enemy_projectiles_near(carrier.position, Balance.PD_BUBBLE_TRIGGER_RANGE):
		if int(p.get("target_id", -1)) != carrier.id:
			continue
		if Vector2(p["pos"]).distance_squared_to(carrier.position) > trigger_r2:
			continue
		match String(p["kind"]):
			"missile": missiles += 1
			"torpedo": torps += 1
	if missiles >= Balance.PD_BUBBLE_TRIGGER_MISSILES or torps >= Balance.PD_BUBBLE_TRIGGER_TORPS:
		carrier.pd_bubble_charges -= 1
		carrier.pd_bubble_until = tv._mission_time + Balance.PD_BUBBLE_DURATION
		tv._notif("PD CURTAIN ENGAGED", 2.5)


func _move_carrier(carrier: TUnit, delta: float) -> void:
	# PD curtain auto-fire — order-agnostic. Triggers on projectile saturation
	# regardless of waypoint state.
	_try_carrier_pd_curtain(carrier)
	if carrier.waypoints.is_empty():
		# Auto-Broadside posture override. With no waypoint and a heavy enemy
		# capital in the broadside envelope, the carrier rotates to put the
		# threat on its beam. Falls through to the default coast-to-stop when
		# nothing qualifies.
		if _try_carrier_broadside(carrier, delta):
			return
		carrier.broadside_target_id = -1
		# No waypoint — coast to a stop instead of drifting forever.
		carrier.velocity = carrier.velocity.move_toward(Vector2.ZERO, carrier.accel * delta)
		carrier.position += carrier.velocity * delta
		return
	# Issuing a waypoint cancels the broadside posture. Renewing only happens
	# inside the no-waypoint branch above.
	carrier.broadside_target_id = -1
	var target: Vector2 = carrier.waypoints[0]
	var diff := target - carrier.position
	var dist := diff.length()
	if dist < 30.0:
		carrier.waypoints.pop_front()
		return
	var desired_heading := diff.angle()
	carrier.facing = tv._tc_combat._rotate_toward(carrier.facing, desired_heading, carrier.turn_rate * delta)
	# Pivot-then-thrust: scale forward thrust by how aligned facing is with the
	# waypoint heading. When pointing 90°+ off target the carrier pivots almost
	# in place instead of sailing past in a wide circle.
	var heading_err := absf(wrapf(desired_heading - carrier.facing, -PI, PI))
	var align := clampf(cos(heading_err), 0.0, 1.0)
	# Ease off thrust as we close the last few hundred units so we don't overshoot.
	var slow := clampf(dist / 200.0, 0.25, 1.0)
	var thrust_dir := Vector2.RIGHT.rotated(carrier.facing)
	var desired_vel := thrust_dir * carrier.speed * align * slow
	carrier.velocity = carrier.velocity.move_toward(desired_vel, carrier.accel * delta)
	carrier.position += carrier.velocity * delta


func _move_wing(wing: TUnit, delta: float) -> void:
	if wing.docked:
		return
	# Gunship passive Flak Cloud — order-agnostic trigger. Saturation conditions
	# (enemy swarm or inbound missile) can fire any frame, not only when a
	# threat is being engaged. Ticking here covers ESCORT idle and PATROL.
	if wing.unit_type == "GUNSHIP":
		tv._abilities._try_passive_flak_cloud(wing)
	# Fighter passive Split-S — wing-level reflex. Trigger evaluates on the
	# leader (charges live there); on fire, the speed/turn boost and the
	# missile-lock break stamp on every craft so the flight breaks together.
	if wing.unit_type == "FIGHTER":
		tv._abilities._try_passive_split_s(wing, delta)
	# Scout passive ping triggers — first-contact, RECON arrival, retreat.
	# Order-agnostic for first-contact (always tick); the RECON-specific
	# triggers gate on order inside the helper.
	if wing.unit_type == "SCOUT":
		tv._abilities._try_passive_scout_ping(wing)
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
			for c: TUnit in crew:
				hull_sum += c.hull
			if hull_sum / float(crew.size()) <= Balance.PLAYER_WING_RTB_HULL:
				tv._commands._assign_order(wing, TV.WingOrder.RECALL)
				tv._notif("%s — DAMAGED, RTB" % tv._hull_label(wing), 3.0)
	match wing.order:
		TV.WingOrder.ESCORT:
			var carrier: TUnit = tv._carrier_for(wing)
			if carrier != null:
				var threat: TUnit = tv._sensors._nearest_enemy_to_carrier(carrier, Balance.ESCORT_THREAT_RANGE)
				if wing.unit_type == "GUNSHIP":
					# Anchored Screen — orbit the protectee at SCREEN_ORBIT_RADIUS
					# even when a threat exists. Omni cannons fire from the orbit
					# arc; the flak passive handles burst defence. Falls through
					# to standard pursuit only when no protectee is in range.
					var protectee: TUnit = tv._abilities._gunship_protectee(wing)
					if protectee != null:
						wing.patrol_angle = fmod(
							wing.patrol_angle + delta * 0.9, TAU
						)
						var orbit_dest: Vector2 = protectee.position + Vector2(
							cos(wing.patrol_angle), sin(wing.patrol_angle)
						) * Balance.GUNSHIP_SCREEN_ORBIT_RADIUS
						tv._tc_combat._steer_toward(wing, orbit_dest, delta)
						return
					if threat != null:
						tv._tc_combat._engage_target(wing, threat, delta)
						return
				if threat != null:
					tv._tc_combat._engage_target(wing, threat, delta)
				elif wing.unit_type == "FRIGATE":
					# Picket — slot ahead of the carrier on the threat vector
					# instead of trailing behind. AA screen meets the threat
					# before it reaches the slow strikers / carrier.
					var dest_p: Vector2 = tv._abilities._frigate_picket_dest(carrier)
					if wing.position.distance_to(dest_p) > 15.0:
						tv._tc_combat._steer_toward(wing, dest_p, delta)
					else:
						wing.facing = tv._tc_combat._rotate_toward(wing.facing,
							(dest_p - carrier.position).angle(),
							wing.turn_rate * delta)
				else:
					var slot_offset := Vector2(
						-90.0 - wing.wing_idx * 30.0,
						(wing.wing_idx - 1.5) * 65.0
					)
					var dest := carrier.position + slot_offset
					if wing.position.distance_to(dest) > 15.0:
						tv._tc_combat._steer_toward(wing, dest, delta)
					else:
						wing.facing = tv._tc_combat._rotate_toward(wing.facing, carrier.facing,
							wing.turn_rate * delta)

		TV.WingOrder.ATTACK:
			var tgt: TUnit = tv._targeting._attack_pick_target(wing)
			if tgt:
				tv._tc_combat._engage_target(wing, tgt, delta)
			else:
				# No visible target — head to nearest last-known position
				var lk := tv._sensors._nearest_last_known_pos(wing.position, wing.team,
					Balance._ATTACK_PREFER_TYPES)
				if lk == Vector2.ZERO:
					lk = tv._sensors._nearest_last_known_pos(wing.position, wing.team, [])
				if lk != Vector2.ZERO:
					if wing.position.distance_to(lk) > 80.0:
						tv._tc_combat._steer_toward(wing, lk, delta)
					else:
						# Arrived at last-known — orbit/search
						wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.6, TAU)
						tv._tc_combat._steer_toward(wing,
							lk + Vector2(cos(wing.patrol_angle), sin(wing.patrol_angle)) * 140.0,
							delta)

		TV.WingOrder.STRIKE:
			var tgt_id := wing.strike_target_id if wing.strike_target_id != -1 else tv._primary_id
			if tgt_id in tv._units and (tv._units[tgt_id] as TUnit).hull > 0.0:
				if tv._vis_set_for(wing.team).has(tgt_id):
					tv._tc_combat._engage_target(wing, tv._units[tgt_id], delta)
				elif tv._last_known_for(wing.team).has(tgt_id):
					# Target in fog — head to last known position
					var lk_pos: Vector2 = tv._last_known_for(wing.team)[tgt_id]["pos"] as Vector2
					if wing.position.distance_to(lk_pos) > 80.0:
						tv._tc_combat._steer_toward(wing, lk_pos, delta)
					else:
						# At last-known, orbit/search until target reappears
						wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.6, TAU)
						tv._tc_combat._steer_toward(wing,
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
			tv._tc_combat._steer_toward(wing, dest, delta)

		TV.WingOrder.RECON:
			# Wide sweep; Scout / Stealth Fighter both retreat when a spotted
			# enemy gets too close — the RECON order is the safe-distance
			# sweep, and both airframes were documented as honoring it.
			wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.4, TAU)
			var sweep_dest := wing.patrol_center + Vector2(
				cos(wing.patrol_angle), sin(wing.patrol_angle)
			) * 400.0
			tv._tc_combat._steer_toward(wing, sweep_dest, delta)
			if wing.unit_type == "RECON" or wing.unit_type == "SCOUT":
				for eid: int in tv._visible_enemy_ids:
					if not (eid in tv._units):
						continue
					var enemy: TUnit = tv._units[eid]
					if enemy.hull > 0.0 and wing.position.distance_to(enemy.position) < Balance.SCOUT_SAFE_DIST:
						var away := (wing.position - enemy.position).normalized()
						tv._tc_combat._steer_toward(wing, wing.position + away * 300.0, delta)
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
					tv._tc_combat._steer_toward(wing, wp_target, delta)

		TV.WingOrder.RECALL:
			var carrier: TUnit = tv._carrier_for(wing)
			if carrier != null:
				if wing.position.distance_to(carrier.position) < 40.0:
					var damage := 1.0 - wing.hull
					wing.docked      = true
					wing.dock_timer  = tv._dock_time(wing, damage)
					wing.dock_total  = wing.dock_timer
					wing.repair_rate = damage / wing.dock_timer if wing.dock_timer > 0.0 else 0.0
					tv._logistics._consume_carrier_ammo_on_dock(wing)
					print("[Tactical] Wing %s RTB — docked, %.0fs rearm." % [wing.unit_type, wing.dock_timer])
				else:
					tv._tc_combat._steer_toward(wing, carrier.position, delta)


func _move_enemy(unit: TUnit, delta: float) -> void:
	# Carrier-class enemies tick their launch cadence regardless of speed.
	if Balance.ENEMY_HANGAR_COMPOSITION.has(unit.unit_type):
		tv._tc_combat._tick_enemy_hangar(unit, delta)
		# Focus broker — one pick per carrier, refreshed at FOCUS_BROKER_INTERVAL
		# cadence with FOCUS_BROKER_LOCK hysteresis. Airborne wings of this
		# carrier soft-bias their target score toward parent.focus_target_id.
		tv._tc_combat._tick_enemy_focus(unit, delta)

	# Enemy small-craft branch off to a separate AI — they're launched from a
	# parent carrier, target friendlies, and RTB to refit when low. Wings fly
	# as flights: leader runs the state machine, followers fly formation.
	if unit.is_wing:
		if unit.craft_idx > 0:
			tv._tc_combat._move_follower(unit, delta)
		else:
			tv._tc_combat._move_enemy_wing(unit, delta)
		return

	# LOGISTIC_STRIKE convoy — enemy transports run on a fixed waypoint toward
	# their jump-out destination. They never engage; the danger is them
	# *escaping*, not fighting back.
	if unit.unit_type == "transport":
		tv._tc_combat._steer_toward(unit, unit.destination, delta)
		if unit.position.distance_to(unit.destination) < 80.0:
			_logistic_transport_escape(unit)
		return

	# STRIKE primary running for the jump-out — overrides _capital_ai_step.
	# Triggered by either the WITHDRAWING posture (set at spawn) or the
	# escape-threshold breakaway (hull < STRIKE_ESCAPE_HULL, latched in
	# _apply_damage). Either way, the primary stops engaging and steers
	# straight for strike_jump_out.
	if unit.is_primary_target and unit.strike_runner:
		tv._tc_combat._steer_toward(unit, unit.strike_jump_out, delta)
		return

	_capital_ai_step(unit, delta, 0)


# Despawn an enemy transport that reached its jump-out point. Counts as an
# escape (one less kill toward the LOGISTIC_STRIKE objective). Spawns a
# jump-out flash so the player sees the convoy slipping through.
func _logistic_transport_escape(transport: TUnit) -> void:
	tv._effects._jump_in(transport.position)   # reuse the jump flash visual
	tv._logistic_escaped += 1
	tv._logistic_transport_ids.erase(transport.id)
	# Hand the primary-target ring to the next live transport, if any.
	if transport.is_primary_target:
		transport.is_primary_target = false
		for tid in tv._logistic_transport_ids:
			if tid in tv._units and (tv._units[tid] as TUnit).hull > 0.0:
				(tv._units[tid] as TUnit).is_primary_target = true
				tv._primary_id = tid
				break
	tv._units.erase(transport.id)
	tv._notif("CONVOY ELEMENT JUMPED OUT", 2.5)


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
			tv._end_mission("CONVOY ANNIHILATED", true)
		2:
			tv._end_mission("CONVOY MAULED", true)
		1:
			tv._end_mission("CONVOY ESCAPED — PARTIAL HIT", false)
		_:
			tv._end_mission("CONVOY ESCAPED", false)


# Despawn a friendly resupply transport that reached its destination jump
# point. Counts as one delivered transport toward the ESCORT_RESUPPLY tier.
# Mirrors _logistic_transport_escape — jump flash, hand-off the primary tag
# to the next live transport so the HUD keeps tracking the spearhead.
func _resupply_transport_delivered(transport: TUnit) -> void:
	tv._effects._jump_in(transport.position)   # reuse jump flash visual
	tv._resupply_delivered += 1
	tv._resupply_transport_ids.erase(transport.id)
	if transport.id == tv._escort_id:
		tv._escort_id = -1
		for tid in tv._resupply_transport_ids:
			if tid in tv._units and (tv._units[tid] as TUnit).hull > 0.0:
				tv._escort_id = tid
				break
	tv._units.erase(transport.id)
	tv._notif("CONVOY ELEMENT DELIVERED", 2.5)
