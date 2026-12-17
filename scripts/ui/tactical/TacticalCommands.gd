extends RefCounted

# Execute commands after scheduling. Ownership checks, wing orders and
# in-system jump channels run identically on every lockstep peer.

const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


# Executes a command's mutation. MUST be the only place these mutations happen,
# so all clients running the same command sequence reach identical state.
func _apply_command(cmd) -> void:
	var K := TV.CommandDataScript.Kind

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
	if TV.CampaignCmds.handles(cmd.kind):
		# DESIGNATE is a strategic-map pick, valid anywhere; every other
		# campaign surface is a base service.
		if cmd.kind == K.DESIGNATE_MISSION or tv._logistics._base_service_allowed(cmd.peer_id):
			TV.CampaignCmds.apply(cmd, cmd.peer_id, tv._sim_tick)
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

	var unit: TV.TUnit = tv._units.get(cmd.unit_id) as TV.TUnit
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
				tv._spawner._launch_wing(unit)
		K.CARRIER_JUMP:
			tv._begin_insys_jump(unit, cmd.v0)
		K.TRAVEL_JUMP:
			tv._sector_lifecycle._apply_travel_jump(unit, cmd.i0)
	tv.queue_redraw()


# The jump's local-player tail. `cam_pos` is RENDER-LOCAL camera state, so the
# snap stays on the view rather than crossing into the sim module; InsysJump
# returns true when the resolving carrier is this client's. Order matches the
# original (camera, then chip) and `insys_jump_dest` is what `dest` was there.
func _resolve_insys_jump(carrier: TV.TUnit) -> void:
	if TV.InsysJump.resolve_insys_jump(tv, carrier):
		tv.cam_pos = carrier.insys_jump_dest
		tv._feedback._notif("IN-SYSTEM JUMP COMPLETE", 2.5)


func _assign_order(unit: TV.TUnit, order: int) -> void:
	# Orders always run on the leader; followers fly formation around it.
	var lead: TV.TUnit = tv._resolve_to_leader(unit)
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
			unit.patrol_angle  = TV.SimRand.randf_key(
				TV.SimRand.mix([tv._sim_tick, unit.id, TV._SALT_PATROL_ANGLE])) * TAU
		TV.WingOrder.RECALL:
			unit.strike_target_id = -1
		TV.WingOrder.RECON:
			unit.patrol_center = unit.position
			unit.patrol_angle  = TV.SimRand.randf_key(
				TV.SimRand.mix([tv._sim_tick, unit.id, TV._SALT_PATROL_ANGLE])) * TAU
