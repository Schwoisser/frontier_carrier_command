extends RefCounted
# Mission logic extracted from TacticalView.gd: the per-tick mission check
# (objective ladder, team elimination, battle outcome), the CARRIER_STRIKE
# jump-out / reinforcement schedulers, DEFEND waves and stealth encounters,
# jump-point layout, and the mission query helpers. Called through
# forwarders on TacticalView; every function reads and writes view state
# via `tv`. Sim path: keep RNG draws and iteration order unchanged.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")
const TUnit = TV.TUnit
const SimRand = preload("res://scripts/net/SimRandom.gd")

# Back-reference to the owning TacticalView. All sim / mission state lives
# there; this helper only holds the logic.
var tv: TV


func _init(view: TV) -> void:
	tv = view


func _check_team_elimination() -> void:
	if tv._match_winner_team >= 0:
		return
	var alive := {0: false, 1: false}
	var present := {0: false, 1: false}
	for u: TUnit in tv._units.values():
		if not u.is_carrier or u.ai_controlled:
			continue
		var t: int = u.team
		if t != 0 and t != 1:
			continue
		present[t] = true
		if u.hull > 0.0:
			alive[t] = true
	# A side that never fielded a HUMAN carrier cannot be eliminated this way —
	# in co-op the AI side has none, so its defeat is "every AI capital dead"
	# instead (Agent #7). Checked only once the AI has actually deployed, so the
	# verdict can't fire on the empty frame before _spawn_coop_ai_fleet runs.
	var dead_0: bool = bool(present[0]) and not bool(alive[0])
	var dead_1: bool = bool(present[1]) and not bool(alive[1])
	if NetManager.is_coop() and tv._coop_ai_deployed and not tv._factions._any_ai_capital_alive():
		dead_1 = true
	if not dead_0 and not dead_1:
		return
	if dead_0 and dead_1:
		tv._match_winner_team = TV.DRAW_TEAM
	else:
		tv._match_winner_team = 1 if dead_0 else 0
	# Banner text + sound are the LOCAL view; _mission_state is the mission
	# owner's result so every client holds the same sim state (§11.9).
	var won: bool = tv._match_winner_team == tv._local_team
	var owner_won: bool = tv._match_winner_team == tv._mission_owner_team()
	var label: String
	if tv._match_winner_team == TV.DRAW_TEAM:
		label = "MUTUAL DESTRUCTION — DRAW"
	elif won:
		label = "ENEMY FLEET ELIMINATED — VICTORY"
	else:
		label = "YOUR FLEET WAS ELIMINATED — DEFEAT"
	_end_mission(label, owner_won, won)


# Battle terminator — runs in place of the mission ladder while _battle_active.
# A side loses when none of ITS COMMANDERS' carriers survive; NPC / garrison
# carriers are not commanders and don't keep a side alive. The local human
# losing their carrier does not end it — the sim runs on until a side is gone.
func _check_battle_outcome() -> void:
	var units: Dictionary = tv._units
	if tv._carrier_id in units and (units[tv._carrier_id] as TUnit).hull <= 0.0 \
			and not tv._local_carrier_lost:
		tv._local_carrier_lost = true
		tv._notif("YOUR CARRIER IS LOST — ALLIED FLEET FIGHTS ON", 6.0)
	var alive := {0: false, 1: false}
	for pid: int in tv._spawner._battle_owner_ids():
		var c: TUnit = units.get(int(tv._carrier_ids.get(pid, -1))) as TUnit
		if c != null and c.hull > 0.0 and (c.team == 0 or c.team == 1):
			alive[c.team] = true
	if bool(alive[0]) and bool(alive[1]):
		return
	var winner: int = _battle_winning_team(bool(alive[0]), bool(alive[1]))
	# Sim outcome is the mission owner's side; the banner is the local view.
	var owner_won: bool = winner != -1 and winner == tv._mission_owner_team()
	if winner == -1:
		tv._mission_resolver._end_battle_with_banner("BATTLE DRAWN — MUTUAL ELIMINATION", false, -1, false)
	elif winner == tv._local_team:
		tv._mission_resolver._end_battle_with_banner("BATTLE WON — ENEMY FLEET ELIMINATED", owner_won, winner, true)
	else:
		tv._mission_resolver._end_battle_with_banner("BATTLE LOST — OUR FLEET ELIMINATED", owner_won, winner, false)


# 0 / 1 for the surviving side, -1 for mutual elimination.
func _battle_winning_team(alive0: bool, alive1: bool) -> int:
	if alive0 and not alive1:
		return 0
	if alive1 and not alive0:
		return 1
	return -1


# `success` is the mission owner's outcome (sim state, identical on every
# client). `local_won` (defaults to `success` — single-player and co-op, where
# the local player is on the owner's side) only colours the banner and picks
# the sound for this client.
func _end_mission(label: String, success: bool, local_won: bool = success) -> void:
	# Mechanism B: capture flip-suppression while the mission is still "active",
	# then settle the occupied sector's control once from the final rosters.
	var was_flip_suppressed := tv._sector_lifecycle._flip_suppressed_for_mission()
	tv._mission_state = "success" if success else "failure"
	tv._end_label     = label
	tv._end_local_won = local_won
	tv._end_timer     = 2.8
	if was_flip_suppressed:
		tv._sector_lifecycle._settle_occupied_flip()
	print("[Tactical] %s" % label)
	if local_won:
		SoundManager.success()
	else:
		SoundManager.failure()


# CARRIER_STRIKE — primary-carrier jump-out timer. Called every frame from
# _check_mission while the primary enemy carrier is alive. Arms the timer
# the first time the carrier's hull crosses CARRIER_JUMP_THRESHOLD; on
# expiry, resolves the mission as partial success (escaped) — the existing
# damage tally still feeds apply_mission_kills minus the carrier itself.
func _tick_carrier_strike_jump_out(carrier: TUnit) -> void:
	if not carrier.jump_out_threshold_triggered \
			and carrier.hull > 0.0 \
			and carrier.hull < Balance.CARRIER_JUMP_THRESHOLD:
		carrier.jump_out_threshold_triggered = true
		carrier.jump_out_until = tv._mission_time + Balance.CARRIER_JUMP_DURATION
		tv._notif("ENEMY CARRIER CHARGING JUMP DRIVE", 3.0)
		SoundManager.wave_alarm()
	# Freeze the countdown while the carrier is under sustained fire from in-range
	# player wings (Mechanism A rework): pushing the deadline forward by the frame
	# delta cancels _mission_time's advance, so the window only burns down when the
	# player lets up. Reads as "it escapes only if you stop shooting it."
	if carrier.jump_out_threshold_triggered \
			and carrier.jump_out_until > 0.0 \
			and (tv._mission_time - carrier.last_damaged_mission_time) < Balance.CARRIER_JUMP_FIRE_GRACE:
		carrier.jump_out_until += tv.get_process_delta_time()
	if carrier.jump_out_threshold_triggered \
			and carrier.jump_out_until > 0.0 \
			and tv._mission_time >= carrier.jump_out_until:
		# Carrier escapes — partial success path.
		# Subtract the carrier from the kill tally before the mission ends —
		# the strike score is for what was actually destroyed, and the
		# carrier escaped. Belt-and-braces: the carrier is a primary target
		# with hull > 0.0 here, so it can't have been counted in
		# _enemy_killed_by_class via the _apply_damage death path.
		# Part 4: this is an ERASE, not a kill — the carrier never died in
		# _apply_damage, so it was never appended to _pending_war_kills and is
		# never streamed to the war state. Nothing to roll back here.
		if carrier.is_primary_target and Balance._ENEMY_TYPE_TO_CLASS.has(carrier.unit_type):
			var k: String = Balance._ENEMY_TYPE_TO_CLASS[carrier.unit_type]
			var cur: int = int(tv._enemy_killed_by_class.get(k, 0))
			if cur > 0:
				tv._enemy_killed_by_class[k] = cur - 1
		# Clear the carrier from _units so it doesn't keep firing /
		# rendering during the end-of-mission overlay; spawn a jump flash
		# at its last position to read the escape on screen.
		tv._effects.jump_flashes.append({"pos": carrier.position, "ttl": 1.4, "life": 1.4})
		SoundManager.jump_tone()
		tv._units.erase(carrier.id)
		if tv._mission:
			tv._mission.outcome_tier = 1
		tv._notif("ENEMY CARRIER ESCAPED", 3.0)
		_end_mission("ENEMY CARRIER ESCAPED", true)


# CARRIER_STRIKE — reinforcement-wave scheduler. Called once per frame
# from _process while the mission is active. Walks the schedule list once
# (via _carrier_strike_reinforce_idx) and spawns 1 destroyer + 2 frigates
# at a flanking jump point on the right edge of the arena. Skipped
# silently when the mission target sector has no enemy-controlled
# adjacency.
func _tick_carrier_strike_reinforcements() -> void:
	if tv._mission == null:
		return
	if tv._mission.mission_type != MissionData.MissionType.CARRIER_STRIKE:
		return
	if tv._carrier_strike_reinforce_idx >= Balance.CARRIER_STRIKE_REINFORCEMENT_TIMES.size():
		return
	# Mechanism A: schedule counts from first contact, not sector-load.
	if tv._mission_engaged_time < 0.0:
		return
	var next_t: float = Balance.CARRIER_STRIKE_REINFORCEMENT_TIMES[tv._carrier_strike_reinforce_idx]
	if (tv._mission_time - tv._mission_engaged_time) < next_t:
		return
	# Time hit — try to spawn. Whether or not a wave actually spawns,
	# advance the index so we don't retest every frame.
	tv._carrier_strike_reinforce_idx += 1
	# Adjacency gate — skip silently if the target sector has no
	# enemy-controlled neighbour to mint reinforcements from.
	var sector_idx: int = tv._mission.target_sector_idx
	if sector_idx < 0 or sector_idx >= WarStateManager.sectors.size():
		return
	var target: SectorData = WarStateManager.sectors[sector_idx]
	var src_sector: SectorData = null
	for nb_idx: int in target.adjacent_indices:
		var nb: SectorData = WarStateManager.sectors[nb_idx]
		if nb.control == SectorData.SectorControl.ENEMY:
			src_sector = nb
			break
	if src_sector == null:
		return
	_spawn_carrier_strike_reinforcement(src_sector.sector_name)


# Spawn 1 destroyer + 2 frigates on the right-edge flanking corridor.
# Uses _new_enemy + _make_aggressive — same path the initial
# CARRIER_STRIKE fleet uses, so units close on the player automatically.
func _spawn_carrier_strike_reinforcement(src_name: String) -> void:
	var rng := RandomNumberGenerator.new()
	# Deterministic (Agent #5): was rng.randomize(). A sector-load builder must
	# lay the identical battlefield on every lockstep peer, so the seed comes
	# from the sector + match seed instead of wall-clock entropy.
	rng.seed = SimRand.mix([tv._sector_seed(), 11])
	# Flank off the player cluster (Mechanism A rework): the static right-edge
	# anchor put reinforcements ~16k px from the brawl on the 8x map. Anchor
	# them ~2800 px to one side of the player centroid (just outside the enemy
	# carrier's 1900 px Standoff-Drift envelope) so they actually arrive at the
	# fight. Falls back to the legacy right-edge corridor if the cluster is empty.
	# Anchor on the mission OWNER's carrier (§11.9) — _carrier_id is per client.
	var ref_carrier: TUnit = tv._mission_owner_carrier()
	var ref_pos: Vector2 = ref_carrier.position if ref_carrier != null \
		else Vector2(TV.WORLD_W * 0.5, TV.WORLD_H * 0.5)
	var centroid := tv._tc_move._player_cluster_centroid(ref_pos, 6000.0)
	if centroid == Vector2.INF:
		centroid = ref_pos
	var side: float = 1.0 if rng.randf() < 0.5 else -1.0
	var anchor := centroid + Vector2(rng.randf_range(-700.0, 700.0), side * rng.randf_range(2400.0, 3200.0))
	anchor.x = clampf(anchor.x, 1130.0, TV.WORLD_W - 1130.0)
	anchor.y = clampf(anchor.y, 1130.0, TV.WORLD_H - 1130.0)
	# Jump-in flash for visual punch (matches stealth-encounter spawns).
	tv._effects.jump_flashes.append({"pos": anchor, "ttl": 1.4, "life": 1.4})
	var d := tv._new_enemy("destroyer", anchor, rng)
	tv._spawner._make_aggressive(d)
	var f1 := tv._new_enemy("frigate", anchor + Vector2(rng.randf_range(120.0, 220.0),
		rng.randf_range(-120.0, 120.0)), rng)
	tv._spawner._make_aggressive(f1)
	var f2 := tv._new_enemy("frigate", anchor + Vector2(rng.randf_range(-220.0, -120.0),
		rng.randf_range(-120.0, 120.0)), rng)
	tv._spawner._make_aggressive(f2)
	SoundManager.wave_alarm()
	tv._notif("REINFORCEMENTS DETECTED — %s" % src_name.to_upper(), 4.0)


# True if any team-0 unit (carrier or wing craft) is within `radius` of any
# team-1 unit. Bounded early-out; only called until the engage latch trips.
func _any_player_near_enemy(radius: float) -> bool:
	var units: Dictionary = tv._units
	var r2 := radius * radius
	for a: TUnit in units.values():
		if a.team != 0 or a.hull <= 0.0:
			continue
		for b: TUnit in units.values():
			if b.team != 1 or b.hull <= 0.0:
				continue
			if a.position.distance_squared_to(b.position) <= r2:
				return true
	return false


# True if the mission owner's carrier is within `radius` of any surviving
# NPC-capital ally — the "relief reached" test for RELIEVE (Mechanism A).
func _carrier_near_npc_ally(radius: float) -> bool:
	var oc: TUnit = tv._mission_owner_carrier()
	if oc == null:
		return false
	var cpos: Vector2 = oc.position
	var r2 := radius * radius
	for u: TUnit in tv._units.values():
		if u.is_npc_capital and u.hull > 0.0 and cpos.distance_squared_to(u.position) <= r2:
			return true
	return false


# True once a team-0 unit has reached the live mission's engagement. Reference
# point is mission-specific: DEFEND keys off the station, everything else off
# the nearest enemy. Drives the _mission_engaged_time latch (Mechanism A).
func _mission_contact(radius: float) -> bool:
	var units: Dictionary = tv._units
	if tv._mission == null:
		return false
	if tv._mission.mission_type == MissionData.MissionType.DEFEND and tv._station_id in units:
		var oc: TUnit = tv._mission_owner_carrier()
		if oc == null:
			return false
		return oc.position.distance_to(units[tv._station_id].position) <= radius
	return _any_player_near_enemy(radius)


func _check_mission() -> void:
	var units: Dictionary = tv._units
	# Co-located campaign battle: side-ELIMINATION ends it, not the per-mission
	# objective ladder below (which assumes one local carrier). Per-commander
	# objectives are scored at resolution via the BattleResult.
	if tv._battle_active:
		_check_battle_outcome()
		return

	# Multiplayer: TEAM ELIMINATION decides the match (Agent #5), and it outranks
	# every per-mission objective — a skirmish has no mission, and in a co-op
	# mission the fight is over the moment one side has no carrier left. Runs
	# before the carrier-destroyed branch so a dead local carrier in a 2v2
	# reports "YOUR TEAM WAS ELIMINATED" only once the WHOLE side is gone.
	# Skirmish only: a campaign match has missions and co-located battles, and
	# resolves them through the same per-owner branches as single-player.
	if tv._mp_skirmish():
		_check_team_elimination()
		# Elimination is the ONLY verdict in a match, so return unconditionally
		# — never fall through to the per-mission branches below. Falling
		# through was a desync: in 2v2/4v4/coop a player whose own carrier dies
		# while a teammate survives would hit the "CARRIER DESTROYED" branch and
		# set _mission_state = "failure" ON THAT CLIENT ONLY, a sim-state
		# divergence from the other peers (it used to freeze _mission_time
		# there too, before the clock ran in every state). A skirmish has no mission anyway
		# (_spawn_sector_contents returns before the objective spawn).
		if tv._carrier_id in units and (units[tv._carrier_id] as TUnit).hull <= 0.0 \
				and not tv._local_carrier_lost:
			# Local feedback only — no sim state is touched.
			tv._local_carrier_lost = true
			tv._notif("YOUR CARRIER IS LOST — ALLIED FLEET FIGHTS ON", 6.0)
			SoundManager.failure()
		return

	# Universal failure: the mission OWNER's carrier destroyed (§11.9 hazard 3).
	# An ally commander's carrier dying does not fail someone else's objective.
	var owner_carrier: TUnit = tv._mission_owner_carrier()
	if owner_carrier != null and owner_carrier.hull <= 0.0:
		_end_mission("CARRIER DESTROYED", false)
		return

	# Mechanism A: stamp first-contact so contact-gated schedules (CARRIER_STRIKE
	# reinforcements + jump-out, DEFEND first wave) begin from the fight, not from
	# the long 8x-map approach cruise. Spatial test → time-accel-immune.
	if tv._mission != null and tv._mission_engaged_time < 0.0 \
			and _mission_contact(Balance.MISSION_ENGAGE_CONTACT_R):
		tv._mission_engaged_time = tv._mission_time
		tv._notif("ENGAGED", 2.0)

	var mtype: MissionData.MissionType = tv._mission.mission_type if tv._mission else MissionData.MissionType.STRIKE
	match mtype:

		MissionData.MissionType.STRIKE:
			# STRIKE outcome ladder, in priority order:
			#   1. Primary destroyed → full success (outcome_tier = 2).
			#   2. Primary reached jump-out while damaged below STRIKE_ESCAPE_HULL
			#      → partial success (outcome_tier = 1). Crippled-but-escaped.
			#   3. Primary reached jump-out at full hull (only possible from
			#      WITHDRAWING posture) → failure (outcome_tier = 0).
			# Posture / runner state lives on the primary TUnit; see _apply_strike_posture
			# and _trigger_strike_escape. CARRIER_STRIKE keeps the original branch
			# below — postures are STRIKE-only.
			if tv._primary_id in units:
				var p: TUnit = units[tv._primary_id]
				# Contact latches (Mechanism A): the WITHDRAWING runner bolts and the
				# REPAIRING hull starts self-repairing only once a player unit closes
				# within STRIKE_CONTACT_RADIUS — so the long approach neither lets the
				# runner auto-escape nor heals the repairer to full before you arrive.
				if (p.strike_armed_runner and not p.strike_runner) \
						or (p.strike_repair_armed and not p.perk_damage_control):
					if _any_player_near_enemy(Balance.STRIKE_CONTACT_RADIUS):
						if p.strike_armed_runner and not p.strike_runner:
							p.strike_runner = true
							p.speed_mul = Balance.STRIKE_WITHDRAW_SPEED_MUL
							p.strike_jump_out = Vector2(TV.WORLD_W - Balance.STRIKE_JUMP_OUT_X, p.position.y)
							tv._notif("PRIMARY BREAKING CONTACT — INTERCEPT", 3.0)
						if p.strike_repair_armed and not p.perk_damage_control:
							p.perk_damage_control = true
				if p.hull <= 0.0:
					if tv._mission:
						tv._mission.outcome_tier = 2
					_end_mission("PRIMARY TARGET DESTROYED", true)
				elif p.position.x > TV.WORLD_W - Balance.STRIKE_JUMP_OUT_X:
					if p.strike_crippled:
						if tv._mission:
							tv._mission.outcome_tier = 1
						_end_mission("TARGET CRIPPLED — ESCAPED", true)
					else:
						if tv._mission:
							tv._mission.outcome_tier = 0
						_end_mission("TARGET ESCAPED", false)

		MissionData.MissionType.CARRIER_STRIKE:
			if tv._primary_id in units and units[tv._primary_id].hull <= 0.0:
				if tv._mission and tv._mission.mission_type == MissionData.MissionType.CARRIER_STRIKE:
					tv._mission.outcome_tier = 2
				_end_mission("PRIMARY TARGET DESTROYED", true)
			elif mtype == MissionData.MissionType.CARRIER_STRIKE \
					and tv._primary_id in units:
				_tick_carrier_strike_jump_out(units[tv._primary_id] as TUnit)

		MissionData.MissionType.INTERCEPT:
			# Mission resolves once every probe has either been killed or has
			# escaped. Live probes still in _units count against resolution;
			# escaped frigates have already been removed in
			# _intercept_frigate_escape, so _all_enemies_dead() returning true
			# means every spawned probe is accounted for.
			if _all_enemies_dead():
				var total: int = maxi(tv._intercept_initial, 1)
				if tv._intercept_escaped == 0:
					tv._intercept_outcome_tier = 3
					_end_mission("PROBE ELIMINATED — CLEAN SWEEP", true)
				elif tv._intercept_escaped >= total / 2:
					tv._intercept_outcome_tier = 0
					_end_mission("PROBE BREACHED OUR LINE", false)
				else:
					tv._intercept_outcome_tier = 1
					_end_mission("PROBE TURNED — INTEL LEAKED", true)

		MissionData.MissionType.SWEEP:
			if _all_type_dead("destroyer"):
				_end_mission("SECTOR CLEARED", true)

		MissionData.MissionType.DEFEND:
			if tv._station_id in units and units[tv._station_id].hull <= 0.0:
				_end_mission("STATION DESTROYED", false)
			elif tv._depot_initial_count > 0 and _depots_lost() > tv._depot_initial_count / 2:
				_end_mission("SUPPLY DEPOTS OVERRUN", false)
			elif tv._command_target_id != -1 and tv._command_target_id in units \
				and units[tv._command_target_id].hull <= 0.0:
				_end_mission("COMMAND CRUISER DESTROYED", true)
			elif tv._all_waves_spawned and _all_enemies_dead():
				_end_mission("STATION DEFENDED", true)

		MissionData.MissionType.RECON:
			# Auto-end only on full success — all 3 nodes scanned. Partial
			# clears (1 / 2 nodes) bank when the player JUMPs out of the sector
			# (_travel_in_place stamps outcome_tier = _nodes_done()); _finish reads
			# outcome_tier to apply the tier-scaled reward.
			if tv._scan_done:
				if tv._mission != null:
					tv._mission.outcome_tier = 3
				_end_mission("SCAN COMPLETE", true)

		MissionData.MissionType.BATTLE:
			if _all_enemies_dead():
				if tv._mission:
					tv._mission.outcome_tier = 2
				_end_mission("ENEMY FLEET DESTROYED", true)
			elif _all_npc_friendlies_dead():
				# Mirror RELIEVE's NPC-line failure: if every team-0 NPC
				# capital we spawned dies, the front has collapsed and the
				# carrier withdraws.
				if tv._mission:
					tv._mission.outcome_tier = 0
				_end_mission("FLEET BROKEN — TACTICAL WITHDRAWAL", false)

		MissionData.MissionType.RELIEVE:
			# Mark relief reached once the carrier closes on a surviving ally, or
			# the grace elapses (Mechanism A). Until then the fail is suppressed
			# and allies take reduced damage (see _apply_damage) so the wounded
			# line survives the now-short approach.
			if not tv._relieve_relief_reached:
				if tv._mission_time >= Balance.RELIEVE_GRACE_SECONDS or _carrier_near_npc_ally(Balance.RELIEVE_RELIEF_RANGE):
					tv._relieve_relief_reached = true
			if _all_enemies_dead():
				_end_mission("ALLIED FLEET RELIEVED", true)
			elif tv._relieve_relief_reached and _all_npc_friendlies_dead():
				_end_mission("ALLIED FLEET DESTROYED", false)

		MissionData.MissionType.ESCORT:
			if tv._escort_id in units:
				var et: TUnit = units[tv._escort_id]
				if et.hull <= 0.0:
					_end_mission("ESCORT TARGET DESTROYED", false)
				elif et.position.distance_to(et.destination) < 70.0:
					# Logistics nudge: each delivered transport bumps supply_credit
					# and lifts the supply tier for a few ticks. Single-transport
					# build today; follow-up agent will scale to a 3-transport convoy.
					if mtype == MissionData.MissionType.ESCORT_RESUPPLY:
						WarStateManager.apply_resupply_credit(1)
					_end_mission("ESCORT SUCCESSFUL", true)

		MissionData.MissionType.ESCORT_RESUPPLY:
			# Convoy of RESUPPLY_CONVOY_SIZE transports. Each transport either
			# jumps out at the destination (despawned + _resupply_delivered++)
			# or dies in flight (stays in _units with hull == 0). Lost count
			# falls out of the surviving live transports — mission resolves
			# when delivered + lost == convoy size.
			var live: int = 0
			for tid in tv._resupply_transport_ids:
				if tid in units and (units[tid] as TUnit).hull > 0.0:
					live += 1
			tv._resupply_lost = Balance.RESUPPLY_CONVOY_SIZE - tv._resupply_delivered - live
			if live == 0:
				if tv._mission:
					tv._mission.outcome_tier = tv._resupply_delivered
				# Tier 3 / 2 are full successes; tier 1 is a partial failure
				# (something got through, but not enough to count as a mission
				# win — half score, no missions_succeeded credit). _finish
				# reads outcome_tier on _mission to do the score math.
				match tv._resupply_delivered:
					3:
						_end_mission("CONVOY DELIVERED — FULL HONOURS", true)
					2:
						_end_mission("CONVOY DELIVERED — PARTIAL", true)
					1:
						_end_mission("ONE SURVIVOR — CONVOY MAULED", false)
					_:
						_end_mission("CONVOY LOST", false)

		MissionData.MissionType.LOGISTIC_STRIKE:
			# Mission resolves once every transport is gone — destroyed OR
			# escaped (any transport reaching jump-out ends the mission, no
			# matter how many are still on the board). Outcome tier is driven
			# by how many non-decoy transports were destroyed; see
			# docs/mission-types.md #7.
			var live: int = 0
			var destroyed_real: int = 0
			for tid in tv._logistic_transport_ids:
				if tid in units:
					var t: TUnit = units[tid]
					if t.hull > 0.0:
						live += 1
					elif not t.is_decoy:
						destroyed_real += 1
			if live == 0 or tv._logistic_escaped > 0:
				tv._tc_move._resolve_logistic_strike(destroyed_real)


func _setup_jump_points() -> void:
	# 2–3 jump points on the right (enemy) edge — used by ambient stealth
	# encounters. DEFEND waves no longer read these: their origins are
	# bastion-relative (see _spawn_next_wave / _defend_bastion_pos).
	# Deterministic (Agent #5): was a bare randi_range, which gave every client a
	# different set of ambient encounter anchors.
	var count := SimRand.randi_range_key(
		SimRand.mix([tv._sector_seed(), TV._SALT_JUMP_POINTS]), 2, 3)
	for i in count:
		var y := TV.WORLD_H * (float(i + 1) / float(count + 1))
		tv._jump_points.append(Vector2(TV.WORLD_W - 80.0, y))


# Travel jump points (Part 2) — derive one edge anchor per adjacent sector of
# the current sector, placed by the *strategic* bearing from this sector to the
# neighbour (ray-box projection onto an inset rectangle). Deterministic — no
# RNG — so the same map always lays jump points at the same edge positions.
# Neighbours whose bearings land within ~2*radius are nudged apart by a fixed
# arc step in a stable (sorted-by-neighbour-index) order.
# Next-hop sector index on the shortest path from the current sector toward
# `target`. Returns the adjacent neighbour to jump to first (or `target` itself
# if it's directly adjacent), or -1 when unreachable / invalid. Used by the
# travel-JP objective highlight so the JP leading toward the designated mission
# reads as the route. BFS over WarStateManager.sectors[].adjacent_indices.
func _next_hop_toward(target: int) -> int:
	var sectors: Array = WarStateManager.sectors
	var root := tv._current_sector_idx
	if root < 0 or root >= sectors.size() or target < 0 or target >= sectors.size():
		return -1
	if root == target:
		return target
	# BFS recording predecessors, then walk back to the first hop off `root`.
	var prev: Dictionary = {root: -1}
	var queue: Array[int] = [root]
	var found := false
	while queue.size() > 0:
		var cur: int = queue.pop_front()
		if cur == target:
			found = true
			break
		for nb in sectors[cur].adjacent_indices:
			if not prev.has(nb):
				prev[nb] = cur
				queue.append(nb)
	if not found and not prev.has(target):
		return -1
	# Walk predecessors back from target until the node whose pred is root.
	var node: int = target
	while int(prev.get(node, -1)) != root and int(prev.get(node, -1)) != -1:
		node = int(prev[node])
	return node


func _setup_travel_jps() -> void:
	tv._travel_jps.clear()
	if tv._current_sector_idx < 0 or tv._current_sector_idx >= WarStateManager.sectors.size():
		return
	var s: SectorData = WarStateManager.sectors[tv._current_sector_idx]
	if s.adjacent_indices.is_empty():
		return
	var center := Vector2(TV.WORLD_W * 0.5, TV.WORLD_H * 0.5)
	# Inset rectangle half-extents (margin keeps points off the literal edge so
	# blips + labels stay on the map).
	const MARGIN := 220.0
	var half_w: float = TV.WORLD_W * 0.5 - MARGIN
	var half_h: float = TV.WORLD_H * 0.5 - MARGIN
	# Stable ordering so the de-collision nudge is deterministic.
	var neighbors: Array = s.adjacent_indices.duplicate()
	neighbors.sort()
	# First pass: raw bearing per neighbour.
	var bearings: Array = []   # Array[float], parallel to `neighbors`
	for n_idx: int in neighbors:
		var ni: int = int(n_idx)
		var ang: float
		if ni >= 0 and ni < WarStateManager.sectors.size():
			var dir: Vector2 = (WarStateManager.sectors[ni].position - s.position)
			if dir.length_squared() < 0.001:
				dir = Vector2.RIGHT
			ang = atan2(dir.y, dir.x)
		else:
			ang = 0.0
		bearings.append(ang)
	# De-collision: any neighbour whose edge point would land within ~2*radius
	# of an already-placed one is bumped by a fixed arc step. Walk in stable
	# order so results don't depend on traversal randomness.
	const ARC_STEP := 0.18   # rad — fixed nudge increment
	const MIN_SEP := Balance.TRAVEL_JP_RADIUS * 2.0
	var placed: Array = []   # Array[Vector2]
	for i in neighbors.size():
		var ang: float = bearings[i]
		var pos := _edge_point_for_bearing(center, ang, half_w, half_h)
		# Nudge until clear of every previously-placed point (bounded retries).
		var tries := 0
		while tries < 32:
			var collided := false
			for p: Vector2 in placed:
				if pos.distance_to(p) < MIN_SEP:
					collided = true
					break
			if not collided:
				break
			ang += ARC_STEP
			pos = _edge_point_for_bearing(center, ang, half_w, half_h)
			tries += 1
		placed.append(pos)
		tv._travel_jps.append({"pos": pos, "neighbor_idx": int(neighbors[i])})


# Ray-box edge projection: cast a ray from `center` at `ang` onto the inset
# rectangle (half-extents half_w/half_h) and return the boundary hit point.
func _edge_point_for_bearing(center: Vector2, ang: float, half_w: float, half_h: float) -> Vector2:
	var d := Vector2(cos(ang), sin(ang))
	# Guard against axis-aligned division by zero.
	var tx: float = half_w / absf(d.x) if absf(d.x) > 0.0001 else INF
	var ty: float = half_h / absf(d.y) if absf(d.y) > 0.0001 else INF
	var t: float = minf(tx, ty)
	return center + d * t


func _defend_bastion_pos() -> Vector2:
	var units: Dictionary = tv._units
	# The live station position if spawned, else the deterministic bastion anchor.
	if tv._station_id in units:
		return units[tv._station_id].position
	return Vector2(TV.WORLD_W * Balance.DEFEND_BASTION_AX, TV.WORLD_H * 0.5)


func _spawn_next_wave() -> void:
	if tv._wave_num >= tv._wave_data.size():
		tv._all_waves_spawned = true
		return
	var wave: Dictionary = tv._wave_data[tv._wave_num]
	tv._wave_num += 1
	tv._notif("WAVE %d INCOMING" % tv._wave_num, 4.0)

	# Deterministic (Agent #5): was rng.randomize(). Keyed on the WAVE NUMBER
	# rather than the sim tick — the wave timer already fires on the same tick on
	# every peer, and a wave-keyed stream keeps the layout stable if the timing
	# is ever re-tuned.
	var wave_key: int = SimRand.mix([tv._sector_seed(), TV._SALT_DEFEND_WAVE, tv._wave_num])
	var rng := RandomNumberGenerator.new()
	rng.seed = wave_key

	# Critical-DEFEND uses asymmetric origins to pressure the player from
	# multiple flanks: wave 1 right-edge (legacy), wave 2 opposite edge,
	# wave 3 pincer (two simultaneous origins), wave 4 boss single origin.
	# Standard-DEFEND keeps the single-origin-per-wave pattern.
	var is_critical_defend: bool = tv._mission != null \
			and tv._mission.is_critical \
			and tv._mission.mission_type == MissionData.MissionType.DEFEND
	var is_boss_wave: bool = bool(wave.get("command", false))

	# Wave origins are BASTION-RELATIVE (Hybrid pull-left): with the station at
	# 0.32·W, far-edge jump points would put waves ~13k px away. Standoff-ring the
	# bastion so waves jump in within carrier-serviceable range and the critical
	# pincer arms actually converge on the stand.
	var bastion := _defend_bastion_pos()
	if is_critical_defend and tv._wave_num == 3 and not is_boss_wave:
		# Pincer wave — split composition in half across the top + bottom flanks.
		var p0: Vector2 = bastion + Vector2(0.0, -Balance.DEFEND_WAVE_STANDOFF)
		var p1: Vector2 = bastion + Vector2(0.0,  Balance.DEFEND_WAVE_STANDOFF)
		_spawn_defend_wave_at(_split_wave(wave, 0), tv._clamp_world(p0), rng, is_boss_wave)
		_spawn_defend_wave_at(_split_wave(wave, 1), tv._clamp_world(p1), rng, is_boss_wave)
	else:
		var origin: Vector2
		if is_critical_defend and tv._wave_num == 2:
			# Opposite-flank push (top or bottom of the bastion).
			# Deterministic flank flip (Agent #5) — was a bare randi() % 2.
			var fy: float = -Balance.DEFEND_WAVE_STANDOFF \
				if SimRand.chance(SimRand.mix([wave_key, 1]), 0.5) \
				else Balance.DEFEND_WAVE_STANDOFF
			origin = bastion + Vector2(0.0, fy)
		else:
			# Enemy-side push (deeper map, right of the bastion). Used by standard
			# waves and critical wave 1 / boss. Jittered in y so repeats vary.
			# Deterministic jitter (Agent #5) — was a bare randf_range.
			origin = bastion + Vector2(Balance.DEFEND_WAVE_STANDOFF,
				SimRand.randf_range_key(SimRand.mix([wave_key, 2]),
					-TV.WORLD_H * 0.18, TV.WORLD_H * 0.18))
		_spawn_defend_wave_at(wave, tv._clamp_world(origin), rng, is_boss_wave)

	if tv._wave_num >= tv._wave_data.size():
		tv._all_waves_spawned = true


func _spawn_defend_wave_at(wave: Dictionary, origin: Vector2,
		rng: RandomNumberGenerator, is_boss_wave: bool) -> void:
	# Spawn one half-or-whole wave's units at a single origin. Extracted from
	# _spawn_next_wave so the pincer path can call it twice.
	var command_assigned := false
	for entry in [["cruisers", "cruiser"], ["destroyers", "destroyer"], ["frigates", "frigate"]]:
		var count: int = wave.get(entry[0], 0)
		for i in count:
			var spread := (float(i) - float(count - 1) * 0.5) * 150.0
			var pos := (origin + Vector2(rng.randf_range(-60, 60), spread)).clamp(
				Vector2(80, 80), Vector2(TV.WORLD_W - 80, TV.WORLD_H - 80))
			var u := tv._new_enemy(entry[1], pos, rng)
			tv._effects._jump_in(pos)
			if tv._station_id in tv._units:
				u.ai_state = "pursue"
				u.target_id = tv._station_id
				u.is_aggressive = true
			# Boss wave: tag the first cruiser as the command target. Killing
			# it ends the mission in victory immediately.
			if is_boss_wave and not command_assigned and entry[1] == "cruiser":
				u.is_primary_target = true
				tv._command_target_id = u.id
				tv._primary_id = u.id
				command_assigned = true
				tv._notif("COMMAND CRUISER DETECTED", 4.0)


func _split_wave(wave: Dictionary, half_idx: int) -> Dictionary:
	# Returns half of the wave composition. half_idx 0 takes ceil-half of
	# every class (so an odd count goes to the first origin); half_idx 1
	# takes the remainder. Drops the "command" flag — pincer waves are not
	# boss waves in the critical-DEFEND timeline.
	var out: Dictionary = {}
	for key in ["frigates", "destroyers", "cruisers"]:
		var total: int = int(wave.get(key, 0))
		var first_half: int = (total + 1) / 2
		out[key] = first_half if half_idx == 0 else total - first_half
	return out


func _maybe_stealth_encounter() -> void:
	if tv._jump_points.is_empty():
		return
	# Deterministic (Agent #7): the encounter's FIRING tick is already a
	# SimRandom roll (see the _encounter_timer branch in _sim_step), but the
	# jump-point pick, the count and the per-frigate offsets were bare global
	# RNG plus an rng.randomize() — three ways for the same encounter to spawn
	# differently on each peer. All keyed on the firing tick.
	var enc_key: int = SimRand.mix([tv._sector_seed(), TV._SALT_STEALTH_PICK, tv._sim_tick])
	var jp: Vector2 = tv._jump_points[
		SimRand.randi_range_key(enc_key, 0, tv._jump_points.size() - 1)]
	var rng := RandomNumberGenerator.new()
	rng.seed = SimRand.mix([enc_key, 1])
	tv._notif("UNIDENTIFIED CONTACT", 3.0)
	for _i in SimRand.randi_range_key(SimRand.mix([enc_key, 2]), 1, 2):
		var offset := Vector2(rng.randf_range(-50, 50), rng.randf_range(-50, 50))
		var u := tv._new_enemy("frigate", jp + offset, rng)
		u.is_stealth = true
		tv._effects._jump_in(jp + offset)


func _all_enemies_dead() -> bool:
	for u in tv._units.values():
		if u.team == 1 and u.hull > 0.0:
			return false
	return true


func _all_type_dead(type: String) -> bool:
	for u in tv._units.values():
		if u.team == 1 and u.unit_type == type and u.hull > 0.0:
			return false
	return true


func _depots_lost() -> int:
	var units: Dictionary = tv._units
	# Count depots that have been destroyed (either erased from _units or
	# hull <= 0). Used by DEFEND to fail when more than half are lost.
	var lost := 0
	for did in tv._depot_ids:
		if did in units:
			var u: TUnit = units[did]
			if u.hull <= 0.0:
				lost += 1
		else:
			lost += 1
	return lost


func _all_npc_friendlies_dead() -> bool:
	# Returns true once every NPC capital from the friendly fleet snapshot is
	# destroyed. Used by RELIEVE to fail the mission when there's nothing
	# left to relieve. Returns false if no NPC friendlies were ever spawned
	# (defensive — RELIEVE always spawns at least one).
	var any_spawned := false
	for u in tv._units.values():
		if u.is_npc_capital:
			any_spawned = true
			if u.hull > 0.0:
				return false
	return any_spawned


func tick_objectives(delta: float) -> void:
	# DEFEND wave timer — mission-only ticker; hard-stops once the mission
	# resolves so a dismissed-debrief player isn't fed fresh DEFEND waves.
	# Mechanism A: the first wave is gated on the carrier reaching the bastion
	# (_mission_engaged_time, set by _mission_contact's station test) so the 8x-map
	# approach doesn't burn waves before the player arrives — with a wall-clock
	# ceiling so a player who never closes is still eventually pressured.
	if tv._mission_state == "active" and not tv._all_waves_spawned and not tv._wave_data.is_empty():
		if tv._mission_engaged_time >= 0.0 or tv._mission_time >= Balance.DEFEND_WAVE_CEILING:
			tv._wave_timer -= delta
			if tv._wave_timer <= 0.0:
				tv._wave_timer = Balance.WAVE_INTERVAL
				_spawn_next_wave()
	_tick_recon(delta)
	_tick_encounters(delta)


func _tick_recon(delta: float) -> void:
	# RECON scan progress (multi-node) — mission-only ticker; hard-stops on
	# resolution so nodes can't be scanned after the objective is over.
	if tv._mission_state == "active" and not tv._scan_nodes.is_empty() and not tv._scan_done:
		_update_scan_node_reveals()
		var all_done := true
		for node in tv._scan_nodes:
			if node["done"]:
				continue
			# Hidden nodes can't be scanned — the 200 px scan radius is small
			# enough that a player would never accidentally roll into one
			# without first surfacing it (Scout sweep / Active Ping).
			if not bool(node.get("revealed", false)):
				all_done = false
				continue
			var in_zone := false
			for u in tv._units.values():
				if u.team == 0 and u.is_wing and not u.docked and u.hull > 0.0:
					if u.position.distance_to(node["center"]) <= node["radius"]:
						in_zone = true
						break
			if in_zone:
				node["progress"] = minf(node["progress"] + delta, Balance.SCAN_NODE_DURATION)
				if node["progress"] >= Balance.SCAN_NODE_DURATION:
					node["done"] = true
					tv._notif("NODE %d/3 SCANNED" % _nodes_done(), 2.5)
			else:
				node["progress"] = maxf(0.0, node["progress"] - delta * 0.4)
			if not node["done"]:
				all_done = false
		if all_done:
			tv._scan_done = true
			tv._notif("SCAN COMPLETE", 3.0)


func _tick_encounters(delta: float) -> void:
	# Stealth encounter timer
	if tv._jump_points.size() > 0 and tv._mission_state == "active":
		tv._encounter_timer -= delta
		if tv._encounter_timer <= 0.0:
			tv._encounter_timer = 180.0
			# Deterministic frame roll (Agent #3) — keyed on the sim tick (+ salt)
			# so the encounter fires on the same tick for every lockstep peer.
			# The sector index keeps two live instances (§11.2) from rolling the
			# same encounter on the same tick (§11.9 hazard 5).
			if SimRand.chance(SimRand.mix([tv._sim_tick, TV._SALT_STEALTH_ENC,
					tv._current_sector_idx]), 0.03):
				_maybe_stealth_encounter()


func _scan_nodes_centroid() -> Vector2:
	if tv._scan_nodes.is_empty():
		return Vector2(TV.WORLD_W * 0.5, TV.WORLD_H * 0.5)
	var sum := Vector2.ZERO
	for node in tv._scan_nodes:
		sum += node["center"] as Vector2
	return sum / float(tv._scan_nodes.size())


func _nodes_done() -> int:
	var n := 0
	for node in tv._scan_nodes:
		if node["done"]:
			n += 1
	return n


# RECON node reveal pass — runs every frame while scan is active. Hidden nodes
# are surfaced by any of:
#   1. Any friendly unit physically entering the node's scan radius (touch).
#   2. A friendly sensor lead (detect_range > 700 — Scout 1000 / Stealth Fighter
#      800) crossing within its detect_range of the node.
#   3. An Active Ping ring whose centre is within PING_RADIUS of the node.
# Reveal is permanent; once revealed, the small "?" cleared and the standard
# scan-zone overlay draws.
const SCAN_REVEAL_DETECT_THRESHOLD := 700.0
# Sensor leads (Scout / Stealth Fighter) surface nodes from this range — wider
# than their raw detect_range so the now-further-apart (ring 2400) nodes stay
# findable by sweeping a lead near them.
const SCAN_REVEAL_DETECT_RADIUS := 1400.0


func _update_scan_node_reveals() -> void:
	if tv._scan_nodes.is_empty():
		return
	for node in tv._scan_nodes:
		if bool(node.get("revealed", false)):
			continue
		var npos: Vector2 = node["center"]
		var nradius: float = float(node.get("radius", Balance.SCAN_NODE_RADIUS))
		var found := false
		# Reveal triggers, in priority order:
		#   1. Any friendly unit physically touching the node (within scan radius).
		#   2. A sensor lead with detect_range > 700 (Scout / Stealth Fighter).
		for u: TUnit in tv._units.values():
			if u.team != 0 or u.hull <= 0.0 or u.docked:
				continue
			var d: float = u.position.distance_to(npos)
			if d <= nradius:
				found = true
				break
			if u.detect_range > SCAN_REVEAL_DETECT_THRESHOLD \
					and d <= maxf(u.detect_range, SCAN_REVEAL_DETECT_RADIUS):
				found = true
				break
		# Active Ping reveal — any live ping whose centre is within PING_RADIUS
		# of the node force-reveals it permanently.
		if not found and not tv._pings.is_empty():
			var pr2: float = Balance.PING_RADIUS * Balance.PING_RADIUS
			for ping: Dictionary in tv._pings:
				var ppos: Vector2 = ping["pos"]
				if ppos.distance_squared_to(npos) <= pr2:
					found = true
					break
		if found:
			node["revealed"] = true
			tv._notif("NODE LOCATED", 2.0)
