extends RefCounted

## Persistent-hub sector load / unload lifecycle and sector transitions
## (commander departure / arrival, write-back, kill-ledger settlement).
## Moved out of TacticalView.gd (pure structural refactor). All state stays
## on the view: this helper reads and writes it through `tv`.

const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


# ---------------------------------------------------------------------------
# Persistent-hub sector load / unload lifecycle (Part 1)
# ---------------------------------------------------------------------------

# Travel to an adjacent sector. Pauses the sim, settles + advances the war for
# the sector being left, tears down the transient battlefield (keeping the
# carrier + wings), loads the destination sector's contents, and repositions
# the carrier at the arrival anchor. War repair is NOT performed here (drydock
# only). The reciprocal-arrival geometry and jump FX are refined by Part 2/10.
# `pid` is the travelling commander (-1 = the local one); the in-place swap is
# taken for whichever commander is alone in the sector (§11.4), so position,
# camera and selection follow that owner rather than "the local player".
func _load_sector(dest_idx: int, pid: int = -1) -> void:
	if dest_idx < 0 or dest_idx >= WarStateManager.sectors.size():
		return
	var tpid: int = GameManager.local_peer_id if pid < 0 else pid
	var is_local: bool = tpid == GameManager.local_peer_id
	var tcid: int = _commander_carrier_id(tpid)
	if not (tcid in tv._units):
		return
	tv._paused = true

	# Capture the origin sector before it's overwritten — the destination places
	# the carrier at the jump point pointing back here (reciprocal arrival).
	var origin_idx: int = tv._current_sector_idx

	# Part 4 kill-boundary: kills now STREAM during play (_flush_pending_kills via
	# _war_flush_timer in _sim_step), so the departing sector has already been decremented as
	# capitals died. Flush any residual un-flushed deltas here, then advance the
	# war with EMPTY kill dicts — re-passing the cumulative _enemy/_friendly_killed
	# tallies would double-subtract already-streamed kills.
	_flush_pending_kills()
	if is_local:
		GameManager.tick_war_for_jump(dest_idx, tv._current_sector_idx, {}, {})
	else:
		GameManager.player(tpid).current_sector_idx = dest_idx

	_unload_sector()
	_reset_kill_ledgers()

	tv._current_sector_idx = dest_idx

	# Arrival handoff (Part 3): if a commander here designated this sector,
	# adopt that mission (per-commander rule, _adopt_designated_mission) and
	# clear ITS OWNER's designation so it can't re-trigger on a future pass.
	# Otherwise the destination has no objective — the ambient sector garrison
	# (Part 4) is the battlefield.
	tv._mission = null
	tv._mission_owner = -1
	if tv._adopt_designated_mission(dest_idx):
		GameManager.clear_designation_for(tv._mission_owner)
	# Mechanism A: a fresh sector starts "cold" — contact-gated schedules wait
	# for the carrier/wings to reach the engagement.
	tv._mission_engaged_time = -1.0
	tv._relieve_relief_reached = false
	tv._intercept_forward_kills = 0
	tv._retreated = false   # jump-abandon may have set it; clear for the new sector
	tv._ai_tuning = tv._factions._enemy_ai_tuning(tv._factions._enemy_tuning_tier())

	tv._spawner._spawn_sector_contents()

	# Arrive at the reciprocal jump point (see _reciprocal_arrival), then
	# reposition the carrier + re-form its airborne wings around it.
	var arrival: Array = _reciprocal_arrival(origin_idx)
	_reset_commander_for_arrival(tpid, arrival[0], arrival[1])

	var tcarrier: TV.TUnit = tv._units.get(tcid) as TV.TUnit
	if is_local and tcarrier != null:
		tv.cam_pos = tcarrier.position
	# Arrival FX — world-anchored hyperspace burst at the drop-in point. Replaces
	# the legacy thin jump-in flash; the richer burst reads as a real jump.
	if tcarrier != null:
		tv.spawn_jump_fx(tcarrier.position, "arrival")
	tv._mission_state = "active"
	tv._mission_time = 0.0
	# The destination may already hold another commander's carrier.
	tv._spawner._sync_co_located_battle()
	# Re-select first airborne wing.
	if is_local:
		tv._selected_id = -1
		for u: TV.TUnit in tv._units.values():
			if u.is_wing and tv._is_local_unit(u) and not u.docked:
				tv._selected_id = u.id
				break
	tv._paused = false
	tv.queue_redraw()


# Arrival anchor for a carrier that jumped in from `origin_idx`: the reciprocal
# jump point — this sector's travel JP whose neighbor_idx points back at the
# sector just left — offset ~250 px inward so the carrier doesn't immediately
# re-trigger _carrier_on_travel_jp, facing into the sector. Falls back to the
# friendly-edge anchor when no reciprocal exists. Pure function of the sector
# layout, so identical on every client. Returns [pos: Vector2, facing: float].
func _reciprocal_arrival(origin_idx: int) -> Array:
	var arrival := Vector2(1415.0, TV.WORLD_H * 0.5)
	var arrival_facing := 0.0
	var center := Vector2(TV.WORLD_W * 0.5, TV.WORLD_H * 0.5)
	for jp in tv._travel_jps:
		if int(jp["neighbor_idx"]) == origin_idx:
			var jp_pos: Vector2 = jp["pos"]
			var inward: Vector2 = (center - jp_pos)
			if inward.length() > 1.0:
				inward = inward.normalized()
			else:
				inward = Vector2.RIGHT
			arrival = jp_pos + inward * 250.0
			# Face into the sector (away from the edge we arrived through).
			arrival_facing = inward.angle()
			break
	return [arrival, arrival_facing]


# Single tuning site for the jump fuel debit, charged to the travelling
# commander: GameManager's flat fields for the local one (mirrored into the
# registry when there is one), its PlayerState for anyone else.
func _apply_jump_cost(pid: int = GameManager.local_peer_id) -> void:
	var target: Object = TV.CampaignCmds.commander(pid)
	if target == GameManager:
		GameManager.consume_resources(TV.JUMP_FUEL_COST, 0.0, 0.0, 0.0)
		TV.CampaignCmds.sync_local(GameManager)
	elif target != null:
		target.fuel = maxf(0.0, float(target.fuel) - TV.JUMP_FUEL_COST)


# Inter-sector travel (Part 2), local entry point. Guards (valid neighbour,
# carrier alive, no jump in flight, enough fuel) and submits a TRAVEL_JUMP
# command; _apply_command re-validates it against synchronized state and the
# sector driver runs the move (SectorSimDriver._travel, §11.4). In
# single-player the command applies on the spot and the lone commander takes
# the in-place swap below, so the jump lands on the click exactly as before.
func _begin_jump(neighbor_idx: int) -> void:
	if tv._jumping:
		return
	if neighbor_idx < 0 or neighbor_idx >= WarStateManager.sectors.size():
		return
	if not (tv._carrier_id in tv._units) or tv._units[tv._carrier_id].hull <= 0.0:
		return
	# Travel is allowed while the mission is active OR resolved (post-debrief
	# navigation); the brief success/failure banner window blocks it.
	if not tv._can_navigate():
		return
	if GameManager.fuel < TV.JUMP_FUEL_COST:
		return
	tv.submit_command(TV.CommandDataScript.travel_jump(tv._carrier_id, neighbor_idx))


# TRAVEL_JUMP validation, on the tick the command executes and against
# synchronized state only: a live commander carrier, an adjacent destination,
# navigation allowed here, and the OWNER's fuel. The move itself is queued on
# the driver, which runs it after every sector has stepped this tick.
func _apply_travel_jump(carrier: TV.TUnit, dest: int) -> void:
	if not carrier.is_carrier or carrier.ai_controlled or carrier.hull <= 0.0:
		return
	if tv._current_sector_idx < 0 or tv._current_sector_idx >= WarStateManager.sectors.size():
		return
	var here: SectorData = WarStateManager.sectors[tv._current_sector_idx]
	if not here.adjacent_indices.has(dest):
		return
	if not tv._can_navigate():
		return
	var pid: int = carrier.owner_peer_id
	var cmdr: Object = TV.CampaignCmds.commander(pid)
	if cmdr == null or float(cmdr.fuel) < TV.JUMP_FUEL_COST:
		return
	tv._get_driver().queue_travel(tv, pid, dest)


# The in-place swap (the pre-§11.4 _begin_jump body): commander `pid` is the
# only human in this sector and nobody is live at `neighbor_idx`, so this
# instance unloads and reloads as the destination. Any bot commanders sharing
# the sector are settled and dropped first — they stay behind on the strategic
# layer. Called by SectorSimDriver._travel.
func _travel_in_place(pid: int, neighbor_idx: int) -> void:
	_abandon_mission_on_departure(pid)

	tv._jumping = true
	_apply_jump_cost(pid)
	# Departure FX at the carrier's current position before the sector unloads.
	var c: TV.TUnit = tv._units.get(int(tv._carrier_ids.get(pid, -1))) as TV.TUnit
	if c != null:
		tv.spawn_jump_fx(c.position, "departure")
	WarStateManager.pending_jump_from = tv._current_sector_idx
	WarStateManager.pending_jump_to = neighbor_idx
	_release_other_commanders(pid)
	_load_sector(neighbor_idx, pid)
	tv._jumping = false


# Tear down the transient battlefield: free every non-persistent unit (keeping
# the player carrier + player wings), clear projectiles / fog / hazards, and
# zero every objective tracker (all hold freed unit ids — a stale id would crash
# _check_mission). The persistent carrier + wings stay in _units.
func _unload_sector() -> void:
	var keep: Dictionary = {}
	for id in tv._units:
		var u: TV.TUnit = tv._units[id]
		# Persistent entities = every HUMAN-commanded carrier / wing, on either
		# side (Agent #5). Single-player: exactly the team-0 player fleet.
		if not u.ai_controlled and (u.is_carrier or u.is_wing):
			keep[id] = u
	tv._units = keep
	# Rebuild the wing index from survivors.
	tv._wing_index.clear()
	for u: TV.TUnit in tv._units.values():
		if u.is_wing:
			tv._wing_flights._register_wing_craft(u)
	# Transient visual / projectile lists — a shot must not cross sectors.
	tv._projectiles.clear()
	tv._proj_next_id = 0    # restart the deterministic projectile-id stream per sector
	tv._tracers.clear()
	tv._flashes.clear()
	tv._explosions.clear()
	tv._shield_seen.clear()
	tv._shield_hit_at.clear()
	tv._jump_flashes.clear()
	tv._jump_fx.clear()          # hyperspace bursts — must not linger into the next sector
	tv._pings.clear()
	# War-tick feedback chips are mission-only; don't leak onto the next sector's HUD.
	tv._wartick_chips.clear()
	tv._wartick_pending_flips.clear()
	# Fog of war is per-sector.
	tv._last_known_by_team = {0: {}, 1: {}}
	tv._visible_enemy_ids.clear()
	tv._scout_seen_capitals.clear()
	# Hazards are per-sector.
	tv._hazards.clear()
	tv._asteroid_hazards.clear()
	# Objective trackers — all reference now-freed unit ids.
	tv._station_id = -1
	tv._escort_id = -1
	tv._escort_dest = Vector2.ZERO
	tv._wave_data.clear()
	tv._wave_num = 0
	tv._wave_timer = 0.0
	tv._all_waves_spawned = false
	tv._depot_ids.clear()
	tv._depot_initial_count = 0
	tv._command_target_id = -1
	tv._logistic_transport_ids.clear()
	tv._logistic_initial_count = 0
	tv._logistic_escaped = 0
	tv._logistic_jump_out = Vector2.ZERO
	tv._resupply_transport_ids.clear()
	tv._resupply_delivered = 0
	tv._resupply_lost = 0
	tv._intercept_initial = 0
	tv._intercept_escaped = 0
	tv._intercept_border_sector = -1
	tv._intercept_outcome_tier = -1
	tv._scan_nodes.clear()
	tv._scan_done = false
	tv._jump_points.clear()
	tv._travel_jps.clear()
	tv._carrier_strike_reinforce_idx = 0
	tv._encounter_timer = 0.0
	tv._primary_id = -1
	tv._inspect_id = -1
	tv._resupply_runs.clear()


# Zero the per-mission kill ledgers for a fresh sector. Called after the jump
# war tick has consumed the departing sector's tallies.
func _reset_kill_ledgers() -> void:
	for k in tv._enemy_killed_by_class:
		tv._enemy_killed_by_class[k] = 0
	for k in tv._friendly_killed_by_class:
		tv._friendly_killed_by_class[k] = 0
	# Drop any un-flushed streaming deltas too — the kills they represent were
	# already settled at the jump boundary (see _load_sector).
	tv._pending_war_kills.clear()
	tv._pending_war_losses.clear()
	tv._war_flush_timer = 0.0


# Per-mission flip policy (Mechanism B). True for missions where letting the
# actively-fought sector flip mid-fight makes the debrief banner disagree with
# the persisted control state. For these, casualties still stream to the roster
# but the flip eval is deferred to resolution / abandon (see _settle_occupied_flip).
# SWEEP / INTERCEPT deliberately KEEP mid-fight flips (screen-clearing softens
# the sector on-theme) and are surfaced via the war-tick chip stack.
func _flip_suppressed_for_mission() -> bool:
	if tv._mission == null or tv._mission_state != "active":
		return false
	match tv._mission.mission_type:
		MissionData.MissionType.DEFEND, \
		MissionData.MissionType.RELIEVE, \
		MissionData.MissionType.BATTLE, \
		MissionData.MissionType.STRIKE, \
		MissionData.MissionType.CARRIER_STRIKE:
			return true
		_:
			return false


# Settle the occupied sector's control once, after a flip-suppressed mission
# resolves or is abandoned. Drains any pending ledger (loss-applying, no flip)
# then runs a single flip eval from the final rosters, so abandonment correctly
# surrenders the sector and a win correctly holds it.
func _settle_occupied_flip() -> void:
	if tv._current_sector_idx < 0:
		return
	if not tv._pending_war_kills.is_empty():
		WarStateManager.apply_mission_kills(tv._current_sector_idx, tv._pending_war_kills, false)
		tv._pending_war_kills.clear()
	if not tv._pending_war_losses.is_empty():
		WarStateManager.apply_friendly_losses(tv._current_sector_idx, tv._pending_war_losses, false)
		tv._pending_war_losses.clear()
	WarStateManager.evaluate_flip_now(tv._current_sector_idx)


# Flush the streaming war-feedback ledgers to the CURRENT sector (Part 4,
# decision #2). Applies the un-flushed capital deaths to enemy_fleet /
# friendly_fleet directly. For non-suppressed missions each call runs
# WarStateManager._evaluate_flip, so the occupied sector can thin and flip
# mid-fight (SWEEP / INTERCEPT / ambient). Flip-suppressed missions record the
# roster change but defer the flip to _settle_occupied_flip. Clears pending after.
func _flush_pending_kills() -> void:
	if tv._current_sector_idx < 0:
		tv._pending_war_kills.clear()
		tv._pending_war_losses.clear()
		return
	var do_flip := not _flip_suppressed_for_mission()
	if not tv._pending_war_kills.is_empty():
		WarStateManager.apply_mission_kills(tv._current_sector_idx, tv._pending_war_kills, do_flip)
		tv._pending_war_kills.clear()
	if not tv._pending_war_losses.is_empty():
		WarStateManager.apply_friendly_losses(tv._current_sector_idx, tv._pending_war_losses, do_flip)
		tv._pending_war_losses.clear()


# Reposition the persistent carrier at the arrival anchor and re-form airborne
# wings around it. Docked wings stay docked (preserve dock_timer). Clears
# combat momentum + AI engagement state so no stale enemy id is carried over.
func _reset_carrier_for_arrival(pos: Vector2, facing: float) -> void:
	_reset_commander_for_arrival(GameManager.local_peer_id, pos, facing)


# _reset_carrier_for_arrival for any commander: keyed on the owner, never on
# "local", so every client re-forms a travelling fleet identically.
func _reset_commander_for_arrival(pid: int, pos: Vector2, facing: float) -> void:
	var cid: int = _commander_carrier_id(pid)
	if not (cid in tv._units):
		return
	var carrier: TV.TUnit = tv._units[cid]
	carrier.position = pos
	carrier.facing = facing
	carrier.velocity = Vector2.ZERO
	carrier.waypoints.clear()
	# Re-form airborne wings around the carrier; clear engagement state.
	var slot := 0
	for u: TV.TUnit in tv._units.values():
		if not (u.is_wing and not u.ai_controlled and u.owner_peer_id == pid):
			continue
		u.velocity = Vector2.ZERO
		u.order = TV.WingOrder.ESCORT
		u.strike_target_id = -1
		u.target_id = -1
		u.ai_state = "patrol"
		u.patrol_center = carrier.position
		if u.docked:
			continue  # stays in the bay; dock_timer preserved
		var foff: Vector2 = tv._formation_offset(u.craft_idx)
		var slot_y: float = (float(slot % 6) - 3.0) * 70.0
		# Deterministic re-form scatter (Agent #5) — was a bare randf_range, so
		# every client re-formed its fleet differently after a sector load.
		var rf_j: float = TV.SimRand.randf_range_key(
			TV.SimRand.mix([TV._SALT_SPAWN_SCATTER, tv._sector_seed(), u.id]), -80.0, -20.0)
		var rf_behind: float = rf_j if carrier.team == 0 else -rf_j
		u.position = carrier.position + Vector2(rf_behind + foff.x, slot_y + foff.y)
		u.facing = carrier.facing
		slot += 1


# ---------------------------------------------------------------------------
# Sector transitions (§11.4, work package 2)
# ---------------------------------------------------------------------------
# The per-instance half of SectorSimDriver._travel. Runs on every client on the
# same tick and reads synchronized state only (owners, _carrier_ids, the
# commander registry, sector layout) — never the local player, camera or
# selection, except in focus_local_carrier, which is view-only.

# Carrier id of commander `pid` on this map: its _carrier_ids entry, falling back
# to _carrier_id for the local commander (a standalone run with no entry).
func _commander_carrier_id(pid: int) -> int:
	var fallback: int = tv._carrier_id if pid == GameManager.local_peer_id else -1
	return int(tv._carrier_ids.get(pid, fallback))


# Human commander? Plain single-player has no registry entry for its (human)
# local player, so an unregistered owner counts as human.
func _is_human_owner(pid: int) -> bool:
	if GameManager.players.has(pid):
		return not bool(GameManager.player(pid).is_bot)
	return true


func has_live_commander(pid: int) -> bool:
	var c: TV.TUnit = tv._units.get(int(tv._carrier_ids.get(pid, -1))) as TV.TUnit
	return c != null and c.hull > 0.0


# Does a human other than `exclude_pid` hold a carrier here? A wrecked
# commander carrier counts — it stays in the sector until the mission flow
# moves it, and its sector must not be torn down under it.
func has_other_human(exclude_pid: int) -> bool:
	for oid: int in tv._carrier_ids:
		if oid != exclude_pid and _is_human_owner(oid):
			return true
	return false


func has_human_commander() -> bool:
	for oid: int in tv._carrier_ids:
		if _is_human_owner(oid):
			return true
	return false


# Commander `pid` leaves this sector for `dest_idx` while the sector stays live
# (another human holds it) or while the destination is already live. Pays the
# jump, writes hull / wings / pilots back to its PlayerState, moves it on the
# strategic map, and removes its carrier and wings. Its roster slot stays, so
# the battle's own BattleResult skips it (_departed_owners) and a rejoin keeps
# its wing offset.
func depart_commander(pid: int, dest_idx: int) -> void:
	_abandon_mission_on_departure(pid)
	_apply_jump_cost(pid)
	var c: TV.TUnit = tv._units.get(int(tv._carrier_ids.get(pid, -1))) as TV.TUnit
	if c != null:
		tv.spawn_jump_fx(c.position, "departure")
	_flush_pending_kills()
	_write_back_commander(pid)
	if pid == GameManager.local_peer_id:
		GameManager.tick_war_for_jump(dest_idx, tv._current_sector_idx, {}, {})
	else:
		GameManager.player(pid).current_sector_idx = dest_idx
	_remove_commander_units(pid)
	if tv._spawner._battle_owner_ids().has(pid):
		tv._departed_owners[pid] = true


# Jumping out of a live designated-mission sector ABANDONS it, if `pid` owns
# the mission. Shared by the in-place swap and the split path (depart_commander).
func _abandon_mission_on_departure(pid: int) -> void:
	# Jumping out of a live designated-mission sector ABANDONS it — the normal
	# travel JP is the leave/withdraw affordance now (the dedicated exit jump node
	# + RETREAT button were removed). Resolve inline, no debrief (jumping forfeits
	# it); _load_sector resets _mission/_mission_state on arrival.
	#   RECON  — bank whatever nodes were scanned (tiers 1/2/0; tier 3 auto-ended).
	#   others — tactical withdrawal: 50%-kill consolation via the _retreated path.
	# Only the mission OWNER's departure abandons it (§11.9); anyone else
	# leaving just drops the objective with the sector unload.
	if tv._mission != null and tv._mission_state == "active" and pid == tv._mission_owner_id():
		# Capture flip-suppression before resolving (it keys off the live state),
		# so we settle the occupied sector's deferred flip exactly as _end_mission
		# would — the jump path bypasses _end_mission.
		var was_flip_suppressed := _flip_suppressed_for_mission()
		if tv._mission.mission_type == MissionData.MissionType.RECON:
			tv._mission.outcome_tier = tv._nodes_done()
			tv._resolve_mission_consequences()
			tv._notif("RECON BANKED — %d/3 NODES" % tv._nodes_done(), 3.0)
		else:
			tv._retreated = true
			tv._resolve_mission_consequences()
			tv._notif("MISSION ABANDONED — TACTICAL WITHDRAWAL", 3.0)
		if was_flip_suppressed:
			_settle_occupied_flip()


# Commander `pid` jumped in from `origin_idx` and this sector is already live:
# join the running instance through the arrival path — roster merge (slots
# never move), the battle starts only if both sides now field a live
# commander, and the carrier drops in at the reciprocal jump point.
func admit_traveler(pid: int, origin_idx: int) -> void:
	if tv._carrier_ids.has(pid):
		return
	var spec = StrategicConductor.build_sector_spec(tv._current_sector_idx)
	if spec == null:
		return
	var traveller = null
	for cs in spec.commanders:
		if int(cs.owner_id) == pid:
			traveller = cs
			break
	if traveller == null:
		return
	tv._departed_owners.erase(pid)
	var was_active: bool = tv._battle_active
	tv._spawner._merge_battle_roster(spec, [traveller])
	tv._spawner.begin_battle(spec)
	if not was_active and tv._battle_active:
		# Same rule as _sync_co_located_battle: no new battle inside the brief
		# success/failure banner window.
		if tv._mission_state != "active" and tv._mission_state != "resolved":
			tv._battle_active = false
		else:
			tv._mission_state = "active"
			tv._local_carrier_lost = false
	var arrival: Array = _reciprocal_arrival(origin_idx)
	tv._spawner._spawn_battle_commander(traveller, arrival[0])
	_reset_commander_for_arrival(pid, arrival[0], arrival[1])
	tv.spawn_jump_fx(arrival[0], "arrival")
	tv._notif("%s JUMPED IN" % String(traveller.display_name), 4.0)


# The traveller in a freshly spawned instance (SectorSimDriver.spawn_instance
# already minted every commander from the sector spec): move it to the
# reciprocal jump point it came through.
func place_traveler(pid: int, origin_idx: int) -> void:
	var arrival: Array = _reciprocal_arrival(origin_idx)
	_reset_commander_for_arrival(pid, arrival[0], arrival[1])
	tv.spawn_jump_fx(arrival[0], "arrival")


# No human holds this sector any more: settle it once. Drains the streaming
# kill ledger with one flip evaluation, writes ONE BattleResult for the
# commanders still on the map (bots; the strategic layer takes their fight on
# from here), and resets the battle state. The driver then frees the instance.
func settle_and_release() -> void:
	_settle_occupied_flip()
	if tv._battle_roster != null:
		tv._write_battle_result(-1)
	tv._battle_roster = null
	tv._battle_active = false
	tv._departed_owners.clear()


# The driver made this the visible instance (the local commander's carrier is
# here now): point the local-carrier reads, camera and selection at it. View
# state only.
func focus_local_carrier() -> void:
	var cid: int = int(tv._carrier_ids.get(GameManager.local_peer_id, -1))
	if cid in tv._units:
		tv._carrier_id = cid
		tv.cam_pos = (tv._units[cid] as TV.TUnit).position
	tv._selected_id = -1
	for u: TV.TUnit in tv._units.values():
		if u.is_wing and tv._is_local_unit(u) and not u.docked:
			tv._selected_id = u.id
			break
	tv.queue_redraw()


# In-place swap prelude: the traveller `pid` is the only human here, so every
# other roster commander (bots) stays behind on the strategic layer. Settle them
# with one BattleResult, drop their units, and reset the battle state; the
# traveller's wings go back to roster slot 0 (no roster in the next sector until
# a co-location sync builds one, which puts the on-map commander first).
func _release_other_commanders(pid: int) -> void:
	if tv._battle_roster == null:
		return
	_flush_pending_kills()
	tv._departed_owners[pid] = true   # not part of this settlement — it travels on
	tv._write_battle_result(-1)
	for oid: int in tv._spawner._battle_owner_ids():
		if oid != pid:
			_remove_commander_units(oid)
	tv._battle_roster = null
	tv._battle_active = false
	tv._departed_owners.clear()
	for u: TV.TUnit in tv._units.values():
		if u.is_wing and not u.ai_controlled and u.owner_peer_id == pid:
			u.wing_idx = u.roster_idx
	_rebuild_wing_index()


# Write commander `pid`'s live fleet back to its campaign state: carrier hull,
# and per roster wing the craft lost, pilot KIA when every craft is down, and
# kills / XP for the pilot. Local commander → GameManager's flat fields
# (mirrored into the registry); anyone else → its PlayerState.
func _write_back_commander(pid: int) -> void:
	var target: Object = TV.CampaignCmds.commander(pid)
	if target == null:
		return
	var c: TV.TUnit = tv._units.get(int(tv._carrier_ids.get(pid, -1))) as TV.TUnit
	if c != null:
		target.carrier_hull_pct = c.hull
	var by_wing: Dictionary = {}   # roster_idx -> [craft spawned, craft alive, kills]
	for u: TV.TUnit in tv._units.values():
		if not u.is_wing or u.ai_controlled or u.owner_peer_id != pid or u.roster_idx < 0:
			continue
		var rec: Array = by_wing.get(u.roster_idx, [0, 0, 0])
		rec[0] = int(rec[0]) + 1
		if u.hull > 0.0:
			rec[1] = int(rec[1]) + 1
		rec[2] = int(rec[2]) + u.kills
		by_wing[u.roster_idx] = rec
	var roster: Array = target.wings
	var ridxs: Array = by_wing.keys()
	ridxs.sort()
	for ridx: int in ridxs:
		if ridx >= roster.size():
			continue
		var rec: Array = by_wing[ridx]
		var spawned: int = int(rec[0])
		var alive: int = int(rec[1])
		var kills: int = int(rec[2])
		# XP per kill matches _evaluate_wing_reports; no mission bonus on a jump.
		GameManager.apply_wing_result_to(roster[ridx] as WingData, spawned - alive,
			alive == 0, false, kills, kills * 12)
	TV.CampaignCmds.sync_local(target)


# Remove commander `pid`'s carrier and wings from this map (dead hulls too).
func _remove_commander_units(pid: int) -> void:
	var gone: Array = []
	for id: int in tv._units:
		var u: TV.TUnit = tv._units[id]
		if u.owner_peer_id == pid and not u.ai_controlled and (u.is_carrier or u.is_wing):
			gone.append(id)
	for id: int in gone:
		tv._units.erase(id)
	tv._carrier_ids.erase(pid)
	_rebuild_wing_index()
	if gone.has(tv._selected_id):
		tv._selected_id = -1
	if gone.has(tv._inspect_id):
		tv._inspect_id = -1


func _rebuild_wing_index() -> void:
	tv._wing_index.clear()
	for u: TV.TUnit in tv._units.values():
		if u.is_wing:
			tv._wing_flights._register_wing_craft(u)
