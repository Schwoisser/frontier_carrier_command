extends RefCounted

# Execute commands after scheduling. Ownership checks, wing orders and
# in-system jump channels run identically on every lockstep peer.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")
const TUnit = TV.TUnit
const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


# Executes a command's mutation. MUST be the only place these mutations happen,
# so all clients running the same command sequence reach identical state.
func _apply_command(cmd) -> void:
	var K := CommandDataScript.Kind

	# Resupply has no target unit — handle before the unit lookup/gate.
	if cmd.kind == K.CALL_RESUPPLY:
		if tv._logistics._can_call_resupply(cmd.peer_id):
			tv._logistics._call_resupply(cmd.peer_id)
		tv.queue_redraw()
		return

	# Campaign-surface commands (spec §11.5) carry no unit either. They act on
	# the commander named by cmd.peer_id — GameManager's flat fields for the
	# local commander, its PlayerState for anyone else — never implicitly on
	# "the local player".
	if CampaignCmds.handles(cmd.kind):
		# DESIGNATE is a strategic-map pick, valid anywhere; every other
		# campaign surface is a base service.
		if cmd.kind == K.DESIGNATE_MISSION or tv._logistics._base_service_allowed(cmd.peer_id):
			CampaignCmds.apply(cmd, cmd.peer_id, tv._sim_tick)
		tv.queue_redraw()
		return
	if cmd.kind == K.LOADOUT_COMMIT:
		if tv._logistics._base_service_allowed(cmd.peer_id):
			tv._logistics._reconcile_wings_to_loadout(cmd.peer_id)
		tv.queue_redraw()
		return
	if cmd.kind == K.DRYDOCK_REPAIR:
		if tv._logistics._base_service_allowed(cmd.peer_id):
			tv._logistics._commit_drydock(cmd.peer_id, cmd.f0)
		tv.queue_redraw()
		return

	var unit: TUnit = tv._units.get(cmd.unit_id) as TUnit
	if unit == null:
		return

	# Ownership gate — skipped for local/single-player (peer_id 0). A networked
	# command may only act on a unit the issuing peer owns.
	if cmd.peer_id != 0 and unit.owner_peer_id != cmd.peer_id:
		return

	match cmd.kind:
		K.SET_ORDER:
			_assign_order(unit, cmd.i0)
		K.SET_STRIKE_TARGET:
			unit.waypoints.clear()
			unit.order = TV.WingOrder.STRIKE
			unit.strike_target_id = cmd.i0
		K.ADD_WAYPOINT:
			unit.waypoints.append(cmd.v0)
			if unit.is_wing:
				unit.order = TV.WingOrder.WAYPOINT
		K.CLEAR_WAYPOINTS:
			unit.waypoints.clear()
			if unit.is_wing and unit.order == TV.WingOrder.WAYPOINT:
				unit.order = TV.WingOrder.ESCORT
		K.DELETE_WAYPOINT:
			if cmd.i0 >= 0 and cmd.i0 < unit.waypoints.size():
				unit.waypoints.remove_at(cmd.i0)
				# Preserve legacy behavior: a wing whose last waypoint is removed
				# drops back to ESCORT (matches the old _try_delete_waypoint).
				if unit.is_wing and unit.waypoints.is_empty() \
						and unit.order == TV.WingOrder.WAYPOINT:
					unit.order = TV.WingOrder.ESCORT
		K.STANCE_TOGGLE:
			tv._abilities._stance_toggle(unit, cmd.s0)
		K.LAUNCH_WING:
			if unit.is_wing and unit.docked:
				tv._launch_wing(unit)
		K.CARRIER_JUMP:
			_begin_insys_jump(unit, cmd.v0)
		K.TRAVEL_JUMP:
			tv._sector_lifecycle._apply_travel_jump(unit, cmd.i0)
	tv.queue_redraw()


func _assign_order(unit: TUnit, order: int) -> void:
	# Orders always run on the leader; followers fly formation around it.
	var lead: TUnit = tv._resolve_to_leader(unit)
	if lead == null:
		return
	unit = lead
	# Order-confirmation cue is LOCAL feedback, not sim state (Agent #8). Under
	# lockstep every client replays every peer's commands, so an ungated cue
	# would chirp whenever a teammate or opponent gave an order. Sim-identical
	# either way — only the speaker differs.
	if tv._is_local_unit(unit):
		SoundManager.wing_order()
	unit.waypoints.clear()
	unit.order = order
	match order:
		TV.WingOrder.STRIKE:
			unit.strike_target_id = tv._primary_id
		TV.WingOrder.PATROL:
			unit.patrol_center = unit.position
			# Deterministic (Agent #3): _assign_order is reachable through the
			# networked command path (SET_ORDER), so a replayed remote PATROL must
			# pick the same start angle on every peer. Key on the sim tick + unit id.
			unit.patrol_angle  = SimRand.randf_key(
				SimRand.mix([tv._sim_tick, unit.id, TV._SALT_PATROL_ANGLE])) * TAU
		TV.WingOrder.RECALL:
			unit.strike_target_id = -1
		TV.WingOrder.RECON:
			unit.patrol_center = unit.position
			unit.patrol_angle  = SimRand.randf_key(
				SimRand.mix([tv._sim_tick, unit.id, TV._SALT_PATROL_ANGLE])) * TAU


# Clamp a requested destination onto the ability's reach. Pure function of two
# world points — identical on every client, so it is safe to call BEFORE the
# command is submitted (the clamped value is what travels on the wire).
func _clamp_insys_jump_dest(src: Vector2, dest: Vector2) -> Vector2:
	var d: Vector2 = dest - src
	var l: float = d.length()
	if l <= Balance.CARRIER_INSYS_JUMP_RANGE or l <= 0.001:
		return Vector2(clampf(dest.x, 0.0, TV.WORLD_W), clampf(dest.y, 0.0, TV.WORLD_H))
	var reached: Vector2 = src + d / l * Balance.CARRIER_INSYS_JUMP_RANGE
	return Vector2(clampf(reached.x, 0.0, TV.WORLD_W), clampf(reached.y, 0.0, TV.WORLD_H))


# CARRIER_JUMP command handler. Starts the uninterruptible channel on the issuing
# peer's carrier. Runs inside _apply_command, so it executes on the SAME sim tick
# on every client. Rejected (silently, like every other command gate) if the unit
# is not a live carrier, is already channeling, or is on cooldown.
func _begin_insys_jump(unit, dest: Vector2) -> void:
	var u: TUnit = unit as TUnit
	if u == null or not u.is_carrier or u.hull <= 0.0:
		return
	if u.insys_jump_remaining > 0.0 or u.insys_jump_cooldown > 0.0:
		return
	u.insys_jump_remaining = Balance.CARRIER_INSYS_JUMP_CHANNEL
	u.insys_jump_dest = _clamp_insys_jump_dest(u.position, dest)
	# Readability: the channel is visible to everyone (charge ring + chip), so the
	# notification is not an information leak — it is the telegraph.
	# Local-only cue + chip (Agent #8). The enemy's charge ring is the telegraph
	# everyone sees; the audio confirm belongs to the player who pressed it.
	if u.id == tv._carrier_id:
		tv._notif("IN-SYSTEM JUMP CHARGING — %ds" % int(Balance.CARRIER_INSYS_JUMP_CHANNEL), 3.0)
		SoundManager.jump_tone()


# Per-tick channel + cooldown advance for every carrier. Called from _sim_step so
# it only ever runs in whole SIM_DT steps (lockstep requirement). A carrier that
# dies mid-channel is the ONLY cancel — handled here by the hull test rather than
# in _apply_damage so the rule lives next to the timer it governs.
func _tick_insys_jumps(delta: float) -> void:
	for u: TUnit in tv._units.values():
		if not u.is_carrier:
			continue
		if u.insys_jump_cooldown > 0.0:
			u.insys_jump_cooldown = maxf(0.0, u.insys_jump_cooldown - delta)
		if u.insys_jump_remaining <= 0.0:
			continue
		if u.hull <= 0.0:
			# Death is the only cancel. No cooldown is charged — the carrier is gone.
			u.insys_jump_remaining = -1.0
			continue
		u.insys_jump_remaining -= delta
		if u.insys_jump_remaining <= 0.0:
			u.insys_jump_remaining = -1.0
			_resolve_insys_jump(u)


# Teleport the carrier and EVERY unit it owns (wings / escorts, airborne or
# docked) to the destination, preserving each unit's offset relative to the
# carrier so the fleet rematerialises in formation. Offsets beyond
# CARRIER_INSYS_JUMP_GATHER are collapsed onto that ring — a wing that was
# halfway across the map arrives with the fleet instead of an equal distance from
# the destination.
func _resolve_insys_jump(carrier: TUnit) -> void:
	var src: Vector2 = carrier.position
	var dest: Vector2 = carrier.insys_jump_dest
	tv.spawn_jump_fx(src, "departure")

	for u: TUnit in tv._units.values():
		if u.hull <= 0.0:
			continue
		if u.id != carrier.id and not _jumps_with_carrier(u, carrier):
			continue
		var off: Vector2 = u.position - src
		var l: float = off.length()
		if l > Balance.CARRIER_INSYS_JUMP_GATHER:
			off = off / l * Balance.CARRIER_INSYS_JUMP_GATHER
		u.position = Vector2(
			clampf(dest.x + off.x, 0.0, TV.WORLD_W),
			clampf(dest.y + off.y, 0.0, TV.WORLD_H))
		# Momentum does not survive a hyperspace hop; the trail would otherwise
		# draw a map-long streak between origin and destination.
		u.velocity = Vector2.ZERO
		u.clear_trail()

	carrier.insys_jump_cooldown = Balance.CARRIER_INSYS_JUMP_COOLDOWN
	tv.spawn_jump_fx(dest, "arrival")
	if carrier.id == tv._carrier_id:
		tv.cam_pos = dest
		tv._notif("IN-SYSTEM JUMP COMPLETE", 2.5)


# Does this unit ride along on its carrier's in-system jump? Everything the same
# peer owns on the same side: wings, escort capitals, docked craft. NPC allies and
# mission props stay put — the ability redeploys YOUR fleet, not the sector.
func _jumps_with_carrier(u: TUnit, carrier: TUnit) -> bool:
	if u.team != carrier.team or u.owner_peer_id != carrier.owner_peer_id:
		return false
	return u.is_wing or u.is_carrier
