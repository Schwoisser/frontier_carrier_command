extends RefCounted

# Per-commander base services, resupply transports and wing maintenance.
# The view schedules the docking, repair and scramble passes in tick order.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")
const TUnit = TV.TUnit
const Weapons = preload("res://scripts/data/Weapons.gd")
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


func tick_base_docking() -> void:
	# Friendly-base dock (Part 6) — when a human commander's carrier first parks
	# at a friendly base, replenish THAT commander's WINGS for free (refill
	# craft / replace KIA pilots / model maintenance). The carrier HULL is NOT
	# healed here — drydock-only repair, at the cost of war ticks (decision #7).
	# Edge-flagged per commander so it fires once per dock and rearms when the
	# carrier leaves the dock zone. Every commander on this map, ascending id,
	# keyed off its own carrier (§11.9 hazard 7) — never the viewer's.
	if tv._base_pos != Vector2.ZERO or not tv._docked_at_base.is_empty():
		for dpid: int in tv._instance_human_ids():
			var at_base_now: bool = _commander_at_friendly_base(dpid)
			var was_docked: bool = bool(tv._docked_at_base.get(dpid, false))
			if at_base_now and not was_docked:
				tv._docked_at_base[dpid] = true
				_replenish_commander_at_base(dpid)
			elif not at_base_now and was_docked:
				tv._docked_at_base.erase(dpid)


# Friendly-base anchor for the current sector (Part 6). When the current sector
# has_friendly_base(), place a dockable base near the friendly map edge.
# Cleared (ZERO) on non-friendly sectors so _carrier_at_friendly_base() reads
# false. Called from _spawn_sector_contents on every sector load.
func _spawn_friendly_base() -> void:
	tv._base_pos = Vector2.ZERO
	tv._docked_at_base.clear()
	if tv._current_sector_idx < 0 or tv._current_sector_idx >= WarStateManager.sectors.size():
		return
	var sec: SectorData = WarStateManager.sectors[tv._current_sector_idx]
	if not sec.has_friendly_base():
		return
	# Near the friendly map edge, in from the carrier arrival lane.
	tv._base_pos = Vector2(900.0, TV.WORLD_H * 0.5)


# True when the LOCAL commander's own carrier is parked within DOCK_RADIUS of
# the friendly base. Gate for the SHOP / DRYDOCK context buttons + the free
# wing-replenish dock, all of which act on the local commander's flat state.
# Resolved through _carrier_of, not _carrier_id: in a bot-only instance
# _carrier_id anchors on a bot's carrier, whose docking must not replenish the
# local roster (§11.9 hazard 3).
func _carrier_at_friendly_base() -> bool:
	return _commander_at_friendly_base(GameManager.local_peer_id)


# True when commander `pid`'s own carrier is parked within DOCK_RADIUS of the
# friendly base. The sim-side form of the gate: the dock replenish and the
# base-service commands (§11.9 hazard 7) evaluate it for the commander that
# issued them, so it reads only synchronized state. The base belongs to the
# friendly side (SectorData.has_friendly_base), so an enemy-side commander
# never docks at it.
func _commander_at_friendly_base(pid: int) -> bool:
	if tv._base_pos == Vector2.ZERO:
		return false
	if CampaignCmds.side_of(pid) != 0:
		return false
	var c: TUnit = tv._carrier_of(pid)
	if c == null or c.hull <= 0.0:
		return false
	return c.position.distance_to(tv._base_pos) <= Balance.DOCK_RADIUS


# Free base-dock wing replenish for commander `pid` (its own roster — the flat
# GameManager fields for the local commander, its PlayerState for anyone else).
# Replacement pilots draw from a SimRandom key over synchronized state (match /
# campaign seed, sim tick, commander), so every lockstep client mints the same
# pilot. The notification is local feedback for the local commander only.
func _replenish_commander_at_base(pid: int) -> void:
	var target: Object = CampaignCmds.commander(pid)
	if target == null:
		return
	var key: int = SimRand.mix([TV._SALT_BASE_DOCK, NetManager.match_seed,
		WarStateManager.campaign_seed, tv._current_sector_idx, tv._sim_tick, pid])
	GameManager.replenish_roster_at_base(target.wings, key)
	CampaignCmds.sync_local(target)
	if pid == GameManager.local_peer_id:
		tv._notif("WINGS REPLENISHED — DOCK AT DRYDOCK TO REPAIR HULL", 3.0)


# Base-service commands (shop, loadout, armory, upgrade, drydock) re-check, on
# the tick they execute, that the issuing commander's carrier is docked at the
# friendly base (§11.9 hazard 7). The UI gate is client-local and a command
# lands a few ticks after the click, so in a networked match the sim decides.
# Single-player keeps the UI gate alone (the command applies on the click).
func _base_service_allowed(pid: int) -> bool:
	if not tv._mp_active():
		return true
	return _commander_at_friendly_base(pid)


# LOADOUT_COMMIT handler. Reconcile commander `pid`'s live wing TUnits to its
# persistent loadout (deployed_wing_indices / reserve_wing_indices on its
# commander target — GameManager for the local commander, else its PlayerState)
# after it edited the loadout / bought wings in the overlay. Robust to: wings already
# airborne (leave them), wings just bought (spawn their craft), and the carrier
# being mid-sector. Counts only ever grow (carrier upgrade adds bays) so no
# unit is stranded.
#
#   DEPLOY  — ensure craft exist (spawn airborne if freshly bought), and launch
#             any that are docked + ready.
#   RESERVE — ensure craft exist (spawn docked if freshly bought) and dock them.
#   STANDBY — (index in neither list) if live craft exist, dock them; never
#             spawn. STANDBY == docked + not auto-scrambled — same on-map state
#             as RESERVE, distinguished only by exclusion from the deploy set.
func _reconcile_wings_to_loadout(pid: int) -> void:
	var target: Object = CampaignCmds.commander(pid)
	var carrier: TUnit = tv._carrier_of(pid)
	if target == null or carrier == null:
		return
	var roster: Array  = target.wings
	var deploy: Array  = target.deployed_wing_indices
	var reserve: Array = target.reserve_wing_indices
	# Roster index -> live wing_idx: in a networked match each player's wings
	# are offset so two players' indices don't collide (Agent #5). Both are 0 in
	# single-player. The side is the carrier's own — never _local_team, which is
	# view-only and would desync a remote commander's reconcile.
	var w_off: int = tv._peer_wing_offset(pid)
	var team: int = carrier.team

	for i in roster.size():
		var wdata: WingData = roster[i]
		if not wdata.is_operational():
			continue
		var in_deploy: bool  = deploy.has(i)
		var in_reserve: bool = reserve.has(i)
		var live: Array = tv._wing_craft(i + w_off, team)

		if live.is_empty():
			# No live TUnits yet — freshly bought (or never spawned) wing.
			# STANDBY wings are not spawned. DEPLOY spawns airborne, RESERVE
			# spawns docked.
			if not in_deploy and not in_reserve:
				continue
			_spawn_wing_craft_for_loadout(i, wdata, not in_deploy, carrier)
			continue

		# Wing already has live craft on the map.
		if in_deploy:
			# Launch any docked + ready craft; leave airborne craft alone.
			var leader: TUnit = tv._wing_leader(i + w_off, team)
			if leader != null and leader.docked \
					and tv._wing_all_ready_to_launch(i + w_off, team):
				tv._launch_wing(leader)
		else:
			# RESERVE or STANDBY — dock every airborne craft so it sits in the
			# bay. Dead craft are skipped by _wing_craft (hull > 0 filter).
			for c: TUnit in live:
				if not c.docked:
					_dock_wing_craft_for_loadout(c)


# Mint the TUnits for a wing that has no live craft yet (freshly bought in the
# overlay). Mirrors the per-craft mint loop in _spawn_wings. `start_docked`
# spawns the flight in the bay (RESERVE / STANDBY); otherwise airborne (DEPLOY).
# Side and owner come from `carrier`.
func _spawn_wing_craft_for_loadout(wing_idx: int, wdata: WingData,
		start_docked: bool, carrier: TUnit) -> void:
	var type_key: String = WingData.WingType.keys()[wdata.wing_type]
	var stats: Array = tv._factions._wing_stats(type_key, wdata.faction)
	wdata.mission_iron_gut_used = false
	var craft_n: int = maxi(1, wdata.craft_count)
	for ci in craft_n:
		var u := tv._spawner._spawn_player_craft(wdata, wing_idx, type_key, stats, ci,
			0, 1, carrier, start_docked)
		tv._units[u.id] = u
		tv._wing_flights._register_wing_craft(u)


# Park a single airborne craft back in the bay — mirror the RTB dock landing so
# the craft becomes immediately relaunchable (no rearm penalty: the loadout edit
# is a between-engagement refit, not a combat RTB). Hull/ordnance already topped
# at base; just reset combat/momentum state.
func _dock_wing_craft_for_loadout(c: TUnit) -> void:
	c.docked = true
	c.dock_timer = 0.0
	c.repair_rate = 0.0
	c.velocity = Vector2.ZERO
	c.order = TV.WingOrder.ESCORT
	c.strike_target_id = -1


# DRYDOCK_REPAIR handler. Repair commander `pid`'s carrier to target_hull and
# advance the war in proportion to the hull restored (decision #7 — drydock is
# the ONLY carrier repair path, and it costs war time — a shared resource, which
# is why this is a command). Surfaces a "+N TICKS — DRYDOCK" note for the local
# commander; sector-flip chips fire automatically off the war_advanced
# subscription (Part 10). Saves after commit (advance_war does not save on its
# own).
func _commit_drydock(pid: int, target_hull: float) -> void:
	var target: Object = CampaignCmds.commander(pid)
	if target == null:
		return
	target_hull = minf(target_hull, 1.0)
	var before: float = float(target.carrier_hull_pct)
	if target_hull <= before + 0.0001:
		return
	var ticks: int = WarStateManager.ticks_for_repair(before, target_hull)
	target.carrier_hull_pct = target_hull
	CampaignCmds.sync_local(target)
	var carrier: TUnit = tv._carrier_of(pid)
	if carrier != null:
		carrier.hull = target_hull
	WarStateManager.advance_war(ticks, "drydock")
	# Local feedback and the autosave only — every client applies every peer's
	# repair. (SaveManager itself writes nothing in a networked match.)
	if pid != GameManager.local_peer_id:
		return
	SaveManager.save_game()
	tv._notif("HULL REPAIRED %.0f%% — WAR +%d TICK%s" % [
		target_hull * 100.0, ticks, ("" if ticks == 1 else "S")], 3.5)
	if SoundManager:
		SoundManager.success()


func tick_resupply(delta: float) -> void:
	# Resupply dock check — each commander's transport docks with THAT
	# commander's carrier (§11.9 hazard 3), in ascending owner order.
	var run_pids: Array = tv._resupply_runs.keys()
	run_pids.sort()
	for rpid: int in run_pids:
		var run: Dictionary = tv._resupply_runs[rpid]
		if bool(run["done"]):
			continue
		var transport: TUnit = tv._units.get(int(run["transport"])) as TUnit
		var run_carrier: TUnit = tv._carrier_of(rpid)
		if transport == null or run_carrier == null:
			continue
		if transport.hull > 0.0:
			if run_carrier.position.distance_to(transport.position) <= Balance.DOCK_RANGE:
				_do_resupply(rpid)
		elif rpid == GameManager.local_peer_id:
			tv._feedback.resupply_msg     = "TRANSPORT DESTROYED"
			tv._feedback.resupply_msg_ttl = 3.0

	if tv._feedback.resupply_msg_ttl > 0.0:
		tv._feedback.resupply_msg_ttl -= delta


# Commander `pid`'s supply run in this sector, or an empty Dictionary.
func _resupply_run(pid: int) -> Dictionary:
	return tv._resupply_runs.get(pid, {})


func _can_call_resupply(pid: int = GameManager.local_peer_id) -> bool:
	# One call per commander per sector visit (reset on sector load).
	# Availability keys off the CURRENT sector, not a designated mission — a
	# supply run can reach the carrier whenever it's in friendly space or
	# adjacent to it. (Previously gated on the mission target sector, so it
	# never fired in an ambient friendly sector.)
	if tv._resupply_runs.has(pid):
		return false
	# Campaign-only: resupply draws on the strategic war state (a sector held
	# by the caller's side, or adjacent to one). v1 skirmish has no supply layer
	# (spec §8). The spawn key folds in the caller (_resupply_key), so two
	# commanders calling on the same tick get distinct lanes.
	if tv._mp_skirmish():
		return false
	if tv._current_sector_idx < 0 or tv._current_sector_idx >= WarStateManager.sectors.size():
		return false
	var held: int = _side_control(CampaignCmds.side_of(pid))
	var here: SectorData = WarStateManager.sectors[tv._current_sector_idx]
	if here.control == held:
		return true
	for adj: int in here.adjacent_indices:
		if (WarStateManager.sectors[adj] as SectorData).control == held:
			return true
	return false


# The SectorControl value that means "held by strategic side `side`" (0 the
# friendly side, 1 the enemy side).
func _side_control(side: int) -> int:
	return SectorData.SectorControl.ENEMY if side == 1 \
		else SectorData.SectorControl.FRIENDLY


# SimRandom key for commander `pid`'s resupply spawn on this tick. The caller
# is folded in only for a real peer id, so single-player (pid 0) keeps its
# historical key — and its historical lanes.
func _resupply_key(pid: int) -> int:
	if pid == 0:
		return SimRand.mix([TV._SALT_RESUPPLY, tv._sector_seed(), tv._sim_tick])
	return SimRand.mix([TV._SALT_RESUPPLY, tv._sector_seed(), tv._sim_tick, pid])


# Spawn commander `pid`'s supply transport (§11.9 hazard 3): stamped with the
# caller's owner id and side, so it steers to and docks with THAT commander's
# carrier (_carrier_for / the dock check in _sim_step) and refills THAT
# commander's stores.
func _call_resupply(pid: int = GameManager.local_peer_id) -> void:
	# Deterministic (Agent #5): the transport's entry lane was a bare
	# randf_range. CALL_RESUPPLY is a networked command, so the spawn must be a
	# pure function of already-synchronized state — the sim tick it executes on.
	var rs_key: int = _resupply_key(pid)
	var spawn_pos := Vector2(40.0,
		SimRand.randf_range_key(rs_key, TV.WORLD_H * 0.25, TV.WORLD_H * 0.75))

	# Spawn transport unit
	var owner_carrier: TUnit = tv._carrier_of(pid)
	var t := TUnit.new()
	t.id = tv._next_id; tv._next_id += 1
	t.team = owner_carrier.team if owner_carrier != null else 0
	t.faction = owner_carrier.faction if owner_carrier != null else 0
	t.owner_peer_id = pid
	t.unit_type = "transport"
	t.position = spawn_pos
	t.facing = 0.0
	t.hull = 1.0
	t.speed = 110.0
	t.accel = 80.0
	t.turn_rate = 1.0
	t.attack_power = 0.0
	t.defense = 0.30   # evasion — small unarmed transport, jinks under fire
	t.attack_range = 0.0
	t.detect_range = 200.0
	tv._units[t.id] = t
	tv._resupply_runs[pid] = {"transport": t.id, "done": false}
	tv._effects._jump_in(spawn_pos)
	print("[Tactical] Resupply transport inbound.")

	_maybe_spawn_interceptor(spawn_pos, t.id, pid)


func _maybe_spawn_interceptor(spawn_pos: Vector2, transport_id: int,
		pid: int = 0) -> void:
	if tv._mission == null:
		return
	var target: SectorData = WarStateManager.sectors[tv._mission.target_sector_idx]
	if target.control != SectorData.SectorControl.CONTESTED:
		return
	# Deterministic (Agent #5): the whole interceptor roll — fire/no-fire, class,
	# offset, and the _new_enemy stat jitter — used global randf() plus an
	# rng.randomize(), making it the single most desync-prone spawn in the file.
	# All four now key off the same already-synchronized (sector, tick) tuple.
	# 0.55 spawn chance — the original was `if randf() > 0.55: return`, i.e. it
	# CONTINUED 55% of the time. Keep the probability on the continue side when
	# inverting the guard. (docs/tactical-ui.md § Resupply states 55%.)
	var ic_key: int = SimRand.mix([_resupply_key(pid), 1]) if pid != 0 \
		else SimRand.mix([TV._SALT_RESUPPLY, tv._sector_seed(), tv._sim_tick, 1])
	if not SimRand.chance(ic_key, 0.55):
		return

	var itype := "frigate" if SimRand.chance(SimRand.mix([ic_key, 2]), 0.6) \
		else "destroyer"
	var offset := Vector2(
		SimRand.randf_range_key(SimRand.mix([ic_key, 3]), -80.0, 80.0),
		SimRand.randf_range_key(SimRand.mix([ic_key, 4]), -80.0, 80.0))
	var rng := RandomNumberGenerator.new()
	rng.seed = SimRand.mix([ic_key, 5])
	var interceptor := tv._new_enemy(itype, spawn_pos + offset, rng)
	interceptor.ai_state = "pursue"
	interceptor.target_id = transport_id
	tv._effects._jump_in(spawn_pos + offset)
	print("[Tactical] Interceptor launched: %s" % itype)


# Commander `pid`'s transport docked: refill THAT commander's stores (flat fields
# for the local commander, its PlayerState otherwise). The status line is local
# feedback for the local commander only.
func _do_resupply(pid: int) -> void:
	var run: Dictionary = tv._resupply_runs.get(pid, {})
	run["done"] = true
	tv._resupply_runs[pid] = run
	var cmdr: Object = CampaignCmds.commander(pid)
	if cmdr != null:
		GameManager.resupply_for(pid,
			1.0 - float(cmdr.fuel),
			1.0 - float(cmdr.rockets),
			1.0 - float(cmdr.torpedoes),
			1.0 - float(cmdr.munitions))
	var tid: int = int(run.get("transport", -1))
	if tid in tv._units:
		tv._units.erase(tid)
	run["transport"] = -1
	if pid == GameManager.local_peer_id:
		tv._feedback.resupply_msg     = "RESUPPLY COMPLETE"
		tv._feedback.resupply_msg_ttl = 3.0
	print("[Tactical] Resupply complete — all resources restored.")


func tick_repairs(delta: float) -> void:
	# Tick rearm timers and repair hull for docked wings
	for unit: TUnit in tv._units.values():
		if unit.is_wing and unit.docked and unit.hull > 0.0 and unit.dock_timer > 0.0:
			unit.dock_timer = maxf(0.0, unit.dock_timer - delta)
			unit.hull = minf(1.0, unit.hull + unit.repair_rate * delta)

	# DAMAGE_CONTROL captain perk — capital wings self-repair while airborne,
	# no carrier-proximity gate. Skips dead/docked/already-full wings.
	for unit: TUnit in tv._units.values():
		if not unit.perk_damage_control or unit.hull <= 0.0 or unit.hull >= 1.0:
			continue
		if unit.docked:
			continue
		unit.hull = minf(1.0, unit.hull + Weapons.CAP_REPAIR_RATE * delta)


func _consume_carrier_ammo_on_dock(wing: TUnit) -> void:
	if wing.max_missiles == 0 and wing.max_ammo == 0 and wing.max_torpedoes == 0:
		return   # capital ship or shuttle — no carrier stores consumed
	var m_frac := float(wing.max_missiles  - wing.missiles)  / float(maxi(wing.max_missiles,  1))
	var a_frac := float(wing.max_ammo      - wing.ammo)      / float(maxi(wing.max_ammo,      1))
	var t_frac := float(wing.max_torpedoes - wing.torpedoes) / float(maxi(wing.max_torpedoes, 1))
	# Charge the wing's OWNER (Agent #8) — in a networked match each player burns
	# their own stores. Routes back to the flat GameManager path for the local
	# peer, so single-player is unchanged.
	GameManager.consume_resources_for(
		wing.owner_peer_id,
		Weapons.FUEL_COST_RTB,
		m_frac * Weapons.RELOAD_ROCKETS,
		t_frac * Weapons.RELOAD_TORPS,
		a_frac * Weapons.RELOAD_MUNITIONS
	)


func tick_auto_scramble(delta: float) -> void:
	# Auto-scramble: if a human commander's carrier just took damage, launch
	# every ready wing THAT commander owns (§11.9 hazard 3 — per owner, not per
	# viewer). A combat-survivability reflex (not a mission ticker) — keep it
	# live while the mission is active OR resolved (combat continues in the
	# persistent sector). Bot commanders are driven by TacticalBotController.
	if tv._scramble_cooldown > 0.0:
		tv._scramble_cooldown = maxf(0.0, tv._scramble_cooldown - delta)
	if tv._can_navigate():
		for spid: int in tv._instance_human_ids():
			var s_carrier: TUnit = tv._carrier_of(spid)
			if s_carrier == null:
				continue
			var ch: float = s_carrier.hull
			if ch < float(tv._carrier_prev_hulls.get(spid, 1.0)) - 0.0001:
				tv._spawner._scramble_ready_wings(spid)
			tv._carrier_prev_hulls[spid] = ch
