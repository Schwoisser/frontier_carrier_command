extends RefCounted
# Mission resolution extracted from TacticalView.gd: battle end + BattleResult
# write-back, the in-place mission resolution (Part 8) and the debrief overlay.
#
# ===========================================================================
#  Mission resolution in place (Part 8)
#
#  The legacy one-shot `_finish()` is decomposed into three pieces:
#    * _evaluate_wing_reports()       — wing/pilot aggregation + apply_wing_result
#    * _resolve_mission_consequences()— score ladder + discretionary war-state
#                                       side-effects (intel / debit / reinforce /
#                                       INTERCEPT leaks). NO kill batch (Part 4
#                                       streams capital deaths to the sector
#                                       during play); NO war tick; NO repair.
#    * _resolve_mission()             — orchestrator, on the sim tick: evaluate →
#                                       consequences (owner-credited) →
#                                       apply_mission_outcome per human (debrief +
#                                       save local-only) → clear the mission →
#                                       host the display-only debrief overlay.
#  The player stays in the live sector throughout — no scene swap to DEBRIEF.
# ===========================================================================

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")
const TUnit = TV.TUnit
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const BattleResultScript = preload("res://scripts/net/BattleResult.gd")
const DebriefScreenScene = preload("res://scenes/DebriefScreen.tscn")

# Back-reference to the owning TacticalView. All sim / mission state lives
# there; this helper only holds the logic.
var tv: TV


func _init(view: TV) -> void:
	tv = view


# `success` is the mission owner's outcome (sim state); `local_won` only
# colours the banner and picks the sound for this client.
func _end_battle_with_banner(label: String, success: bool, winning_team: int,
		local_won: bool) -> void:
	tv._mission_state = "success" if success else "failure"
	tv._end_label = label
	tv._end_local_won = local_won
	tv._end_timer = 2.8
	tv._battle_active = false
	# A battle is a contested-sector engagement — settle its flip from the final
	# rosters exactly like a flip-suppressed mission.
	tv._sector_lifecycle._settle_occupied_flip()
	print("[Tactical] %s" % label)
	if local_won:
		SoundManager.success()
	else:
		SoundManager.failure()
	_end_battle(winning_team)


# Tactical → strategic exit (frozen contract, BattleResult.gd): per-commander
# survival, carrier hull, surviving wings and resources, handed to
# GameManager.apply_battle_result. The kill ledgers are NOT re-reported: every
# capital death already streamed to the sector (_flush_pending_kills, and
# _settle_occupied_flip drained the rest just before this), so passing the
# cumulative _enemy/_friendly_killed_by_class would subtract them twice.
func _end_battle(winning_team: int) -> void:
	_write_battle_result(winning_team)


# Build and apply this sector's BattleResult for every roster commander still
# here (owners who travelled out were written back on departure). The single
# place a battle reports to the strategic layer; battle_result_written lets
# tests count it.
func _write_battle_result(winning_team: int) -> void:
	var result = BattleResultScript.new()
	result.sector_idx = tv._current_sector_idx
	result.winning_team = winning_team
	if tv._battle_roster != null:
		for cs in tv._battle_roster.commanders:
			if tv._departed_owners.has(int(cs.owner_id)):
				continue
			result.commanders.append(_build_commander_outcome(cs, winning_team))
	# apply_battle_result ends by pulling the local commander's PlayerState into
	# the flat fields, so make sure the registry holds the live values first.
	CampaignCmds.sync_local(GameManager)
	if GameManager.has_method("apply_battle_result"):
		GameManager.apply_battle_result(result)
	tv.battle_result_written.emit(result)


func _build_commander_outcome(spec, winning_team: int):
	var units: Dictionary = tv._units
	var co = BattleResultScript.CommanderOutcome.new()
	co.owner_id = int(spec.owner_id)
	var carrier: TUnit = units.get(int(tv._carrier_ids.get(co.owner_id, -1))) as TUnit
	co.survived = carrier != null and carrier.hull > 0.0
	co.carrier_hull_pct = carrier.hull if co.survived else 0.0
	# Surviving wings grouped by roster_idx (the commander's own 0-based roster
	# index — wing_idx carries the per-peer offset, roster_idx does not).
	var by_wing: Dictionary = {}   # roster_idx -> [craft_alive, hull_sum]
	for u: TUnit in units.values():
		if not u.is_wing or u.hull <= 0.0 or u.owner_peer_id != co.owner_id:
			continue
		var rec: Array = by_wing.get(u.roster_idx, [0, 0.0])
		rec[0] = int(rec[0]) + 1
		rec[1] = float(rec[1]) + u.hull
		by_wing[u.roster_idx] = rec
	for ridx: int in by_wing:
		var rec: Array = by_wing[ridx]
		var alive: int = int(rec[0])
		co.wings_surviving.append({
			"wing_idx": ridx, "craft_alive": alive,
			"hull": float(rec[1]) / float(maxi(alive, 1)),
		})
	# Per-commander stores aren't depleted in battle yet — report the at-entry
	# pools back unchanged for the writeback.
	co.resources = {
		"fuel": float(spec.fuel), "rockets": float(spec.rockets),
		"torpedoes": float(spec.torpedoes), "munitions": float(spec.munitions),
	}
	# v1: winners who survived bank tier 2, everyone else tier 0.
	co.objective_outcome_tier = 2 if (co.survived and int(spec.team) == winning_team) else 0
	co.score_delta = 0
	return co


# Aggregate per-wing performance, apply the results to each wing's OWNER roster
# (_wing_data_for — §11.9 hazard 2; bot rosters are written back by
# apply_battle_result instead), and return the display reports. Multi-craft
# wings aggregate per wing_idx so each wing is reported once. craft_lost =
# launch count - live count at mission end; pilot KIA only when every craft of
# the wing is dead. Returns {pilot_reports: Array, wing_reports: Array}.
func _evaluate_wing_reports() -> Dictionary:
	var units: Dictionary = tv._units
	var pilot_reports: Array = []
	var wing_reports:  Array = []
	var processed_wings: Dictionary = {}

	for unit: TUnit in units.values():
		if not unit.is_wing or unit.wing_idx < 0:
			continue
		if processed_wings.has(unit.wing_idx):
			continue
		processed_wings[unit.wing_idx] = true
		var wd: WingData = tv._wing_data_for(unit)
		if wd == null:
			continue

		# Sum stats across all craft of the wing (alive or not).
		var wing_kills := 0
		var live_count := 0
		var hull_sum := 0.0
		var any_iron_gut := false
		for u: TUnit in units.values():
			if u.is_wing and u.wing_idx == unit.wing_idx and u.team == unit.team:
				wing_kills += u.kills
				if u.hull > 0.0:
					live_count += 1
				hull_sum += u.hull
				if u.perk_iron_gut:
					any_iron_gut = true

		var pre_mission_count: int = maxi(wd.craft_count, 1)
		var craft_lost: int = clampi(pre_mission_count - live_count, 0, pre_mission_count)
		# Mean live hull % across survivors — meaningful health number for
		# wings that took partial losses; 0.0 if every craft is dead.
		var live_mean_hull: float = (hull_sum / float(live_count)) if live_count > 0 else 0.0
		var pilot_kia: bool = live_count == 0
		var pilot_wounded: bool = (not pilot_kia) and live_mean_hull < 0.55
		# IRON_GUT — first wing wipe downgrades to wounded. Flag lives on
		# WingData so it survives RTB+relaunch and resets only on mission start.
		if pilot_kia and any_iron_gut and not wd.mission_iron_gut_used:
			pilot_kia = false
			pilot_wounded = true
			wd.mission_iron_gut_used = true
		var xp: int = wing_kills * 12 + (20 if tv._mission_state == "success" else 5)

		pilot_reports.append({
			"wing_type":  wd.type_label(),
			"pilot_name": wd.pilot.pilot_name if wd.pilot else "—",
			"callsign":   wd.pilot.callsign   if wd.pilot else "—",
			"kills":      wing_kills,
			"kia":        pilot_kia,
			"wounded":    pilot_wounded,
			"hull_pct":   live_mean_hull,
		})
		wing_reports.append({
			"wing_type":  wd.type_label(),
			"craft_lost": craft_lost,
			"model":      wd.model_label(),
		})
		if tv._is_human_commander(unit.owner_peer_id):
			GameManager.apply_wing_result_to(wd, craft_lost,
				pilot_kia, pilot_wounded, wing_kills, xp)

	return {"pilot_reports": pilot_reports, "wing_reports": wing_reports}


# Apply the score ladder and the discretionary war-state side-effects, returning
# the score gained. Persistent-hub kill-boundary (decision #2): capital deaths
# STREAM to the current sector during play (_flush_pending_kills) — this function
# must NOT re-apply _enemy/_friendly_killed_by_class to the sector (no double
# count), and does NOT tick the war or repair the carrier. It owns only:
#   * score / missions_succeeded / outcome_tier,
#   * intel reveal (RECON / SWEEP), production debit (LOGISTIC_STRIKE),
#     friendly reinforcement (RELIEVE / INTERCEPT clean sweep), and INTERCEPT
#     escape leaks — none of which are map deaths, so they don't double-count.
# May mutate _mission_state (RECON resolves its own success/failure by tier).
func _resolve_mission_consequences() -> int:
	# RECON tier — for retreats on a RECON mission, count whatever was
	# scanned. _check_mission stamps tier 3 on full success; tier 1/2 only get
	# stamped here when the player resolved the mission via RETREAT.
	var is_recon: bool = tv._mission != null \
		and tv._mission.mission_type == MissionData.MissionType.RECON
	if is_recon and tv._mission.outcome_tier == 0:
		tv._mission.outcome_tier = tv._missions._nodes_done()

	# ── Score ──────────────────────────────────────────────────────────────
	# Outcome tier gates score and missions_succeeded:
	#   2 = full success (default).
	#   1 = partial success (CARRIER_STRIKE: carrier escaped, escort smashed.
	#       STRIKE: TARGET CRIPPLED — ESCAPED.) Half score, missions_succeeded
	#       NOT incremented.
	#   3 = LOGISTIC_STRIKE full convoy wipe — full score + 20%.
	#   0 = failure / unset.
	var score_gained := 0
	var is_logistic_strike: bool = tv._mission != null \
		and tv._mission.mission_type == MissionData.MissionType.LOGISTIC_STRIKE
	var is_resupply: bool = tv._mission != null \
		and tv._mission.mission_type == MissionData.MissionType.ESCORT_RESUPPLY
	# ESCORT_RESUPPLY RETREAT banks whatever already jumped out (abandon-only
	# anchor): on a mid-convoy withdrawal the tier wasn't stamped by _check_mission
	# (transports still live), so credit the delivered count here and let the
	# is_resupply branch apply the tiered score + supply credit instead of the
	# flat 50%-kill retreat consolation.
	if is_resupply and tv._retreated and tv._mission.outcome_tier == 0:
		tv._mission.outcome_tier = tv._resupply_delivered
	if is_recon:
		# RECON uses a tiered reward independent of _mission_state. Tier 3 is
		# the only path that flips the run to a "true success" (full +20%
		# score and missions_succeeded ticked). Tier 2 grants full base score
		# and ticks missions_succeeded but no bonus. Tier 1 grants half score
		# and no completion credit. Tier 0 is a fail (no score).
		var base_recon: int = 100 * (tv._mission.difficulty if tv._mission else 1)
		match tv._mission.outcome_tier:
			3:
				score_gained = int(round(float(base_recon) * 1.2))
				_credit_mission_owner(score_gained, true)
				tv._mission_state = "success"
			2:
				score_gained = base_recon
				_credit_mission_owner(score_gained, true)
				tv._mission_state = "success"
			1:
				score_gained = base_recon / 2
				_credit_mission_owner(score_gained, false)
				tv._mission_state = "failure"
			_:
				score_gained = 0
				tv._mission_state = "failure"
	elif is_resupply:
		# Tiered ESCORT_RESUPPLY scoring keyed on outcome_tier (delivered count).
		# tier 3 → 1.20× full score + missions_succeeded++
		# tier 2 → full score + missions_succeeded++
		# tier 1 → half score, no missions_succeeded credit (mission_state is
		#          "failure" — see _check_mission)
		# tier 0 → no score, no credit
		var base_score: int = 100 * (tv._mission.difficulty if tv._mission else 1)
		var tier: int = tv._mission.outcome_tier if tv._mission else 0
		match tier:
			3:
				score_gained = int(round(float(base_score) * 1.20))
				_credit_mission_owner(score_gained, true)
			2:
				score_gained = base_score
				_credit_mission_owner(score_gained, true)
			1:
				score_gained = base_score / 2
				if score_gained > 0:
					_credit_mission_owner(score_gained, false)
		# Apply supply-credit nudge — one credit per delivered transport.
		if tier > 0:
			WarStateManager.apply_resupply_credit(tier)
	elif tv._mission_state == "success":
		var tier: int = tv._mission.outcome_tier if tv._mission else 2
		var base_score: int = 100 * (tv._mission.difficulty if tv._mission else 1)
		if tier == 1:
			score_gained = base_score / 2
		elif is_logistic_strike and tier == 3:
			score_gained = int(round(float(base_score) * 1.20))
		else:
			score_gained = base_score
		_credit_mission_owner(score_gained, tier != 1)
	elif is_logistic_strike and tv._mission.outcome_tier == 1:
		# Partial LOGISTIC_STRIKE — one transport killed but the rest got
		# through. Half score, no mission-completion credit, no debit.
		score_gained = int(round(float(100 * tv._mission.difficulty) * 0.5))
		if score_gained > 0:
			_credit_mission_owner(score_gained, false)
	elif tv._retreated:
		# Tactical withdrawal: 50% of per-kill score, no mission completion.
		var kill_total := 0
		for k in tv._enemy_killed_by_class:
			kill_total += int(tv._enemy_killed_by_class[k]) * int(Balance.KILL_SCORE.get(k, 0))
		score_gained = int(float(kill_total) * Balance.RETREAT_SCORE_MULT)
		if score_gained > 0:
			_credit_mission_owner(score_gained, false)

	# ── Discretionary war-state side-effects (NOT map deaths) ──────────────
	var sector_idx: int = tv._mission.target_sector_idx if tv._mission else -1
	# RECON tiered reward — all three branches feed the strategic layer:
	#   tier 3 (full clear): unlock roster (mark_scanned) AND reveal current
	#       fleet composition for the next 3 war ticks.
	#   tier 2: unlock the roster only.
	#   tier 1: short live-intel reveal (1 tick) but no permanent unlock.
	if sector_idx >= 0 and is_recon:
		match tv._mission.outcome_tier:
			3:
				WarStateManager.mark_scanned(sector_idx)
				WarStateManager.apply_intel_reveal(sector_idx, 3)
			2:
				WarStateManager.mark_scanned(sector_idx)
			1:
				WarStateManager.apply_intel_reveal(sector_idx, 1)
			_:
				pass
	# LOGISTIC_STRIKE — stall the sector's production for the next war tick(s).
	# Tier 3 (full convoy wipe) doubles the debit; tier 2 lands the standard
	# 1-tick stall; tiers 0–1 grant none. The debit is consumed by the next jump
	# war tick (persistent-hub) — production is skipped for that many ticks.
	if sector_idx >= 0 and is_logistic_strike:
		var debit_ticks: int = 0
		match tv._mission.outcome_tier:
			3: debit_ticks = 2
			2: debit_ticks = 1
		if debit_ticks > 0:
			WarStateManager.apply_production_debit(sector_idx, debit_ticks)
	# RELIEVE outcome — set the tier and, on success, feed surviving NPC capitals
	# back into the sector's friendly_fleet so a successful relief entrenches the
	# sector. Counted by unit_type from team-0 NPC capitals still alive at
	# mission end (excludes the player carrier and player capital wings). This is
	# a reinforcement edit, not a map-death rollback, so it does NOT double-count
	# against the streamed kills.
	if tv._mission and tv._mission.mission_type == MissionData.MissionType.RELIEVE:
		tv._mission.outcome_tier = 2 if tv._mission_state == "success" else 0
		if sector_idx >= 0 and tv._mission_state == "success":
			var by_class: Dictionary = {}
			for u: TUnit in tv._units.values():
				if not u.is_npc_capital or u.hull <= 0.0:
					continue
				if not Balance._ENEMY_TYPE_TO_CLASS.has(u.unit_type):
					continue
				var k: String = Balance._ENEMY_TYPE_TO_CLASS[u.unit_type]
				by_class[k] = int(by_class.get(k, 0)) + 1
			if not by_class.is_empty():
				WarStateManager.apply_friendly_reinforcement(sector_idx, by_class)
	# SWEEP full-clear — the destroyer screen is gone and our scouts walked
	# the corridor. Mark the sector intel-revealed for the next 2 war ticks
	# so the strategic overlay surfaces the live enemy roster instead of the
	# stale snapshot. outcome_tier=2 flags the bonus tier for downstream consumers.
	if sector_idx >= 0 and tv._mission_state == "success" \
			and tv._mission and tv._mission.mission_type == MissionData.MissionType.SWEEP:
		WarStateManager.apply_intel_reveal(sector_idx, 2)
		tv._mission.outcome_tier = 2
	# INTERCEPT war-state feedback. Each escaped probe leaks intel — apply as
	# one frigate of friendly losses on the friendly border sector the probe
	# was reporting back to. A clean sweep (tier 3, zero escapes) instead
	# scrambles a recon screen of one frigate as a small reinforcement. These
	# are border-sector edits (not the occupied-sector map deaths Part 4
	# streams), so they don't double-count.
	if tv._mission and tv._mission.mission_type == MissionData.MissionType.INTERCEPT \
			and tv._intercept_border_sector >= 0:
		if tv._intercept_escaped > 0:
			WarStateManager.apply_friendly_losses(
				tv._intercept_border_sector, {"frigates": tv._intercept_escaped})
		# Reinforcement bonus only for a forward intercept — the player committed
		# wings to kill probes mid-map rather than camping the goal line. A clean
		# sweep that was all goal-line swats still wins (tier 3) but earns no
		# scrambled recon screen.
		if tv._intercept_outcome_tier == 3 \
				and tv._intercept_forward_kills * 2 >= tv._intercept_initial:
			WarStateManager.apply_friendly_reinforcement(
				tv._intercept_border_sector, {"frigates": 1})

	return score_gained


# Score + missions_succeeded go to the commander that owns the objective
# (§11.9 hazard 2), never implicitly to the local player. A bot-only instance
# (owner -1) credits nobody.
func _credit_mission_owner(amount: int, succeeded: bool) -> void:
	GameManager.credit_mission_for(tv._mission_owner_id(), amount, succeeded)


# Orchestrator (Part 8, §11.9 hazard 2). Resolves a mission in place ON THE SIM
# TICK, identically on every client and in hidden instances: evaluate the wing
# reports (each wing onto its owner's roster), apply the scoring + war-state
# consequences (credited to the mission owner), record every human commander's
# carrier hull as-is (NO repair, NO war tick, decision #2/#3/#7), then clear the
# mission straight away. The debrief is display-only: the LOCAL commander, if it
# fought here, gets the payload + save (apply_mission_outcome, local-only) and,
# in a visible instance, the overlay. Dismissing it only closes the panel.
func _resolve_mission() -> void:
	# Snapshot control + supply tier BEFORE the consequence hooks (which can flip
	# a sector via reinforcement / friendly-loss edits) so the WAR UPDATE panel
	# diffs against the pre-resolution state.
	var ctrl_before: Array[int] = []
	var tier_before := WarStateManager.supply_tier
	for s in WarStateManager.sectors:
		ctrl_before.append(s.control)

	var owner: int = tv._mission_owner_id()
	var reports: Dictionary = _evaluate_wing_reports()
	var score_gained: int = _resolve_mission_consequences()

	# Diff sector changes against the pre-resolution snapshot.
	var sector_changes: Array = []
	for i in WarStateManager.sectors.size():
		if ctrl_before[i] != WarStateManager.sectors[i].control:
			sector_changes.append({
				"name": WarStateManager.sectors[i].sector_name,
				"from": ctrl_before[i],
				"to":   WarStateManager.sectors[i].control,
			})

	# Every human commander that fought here records its own carrier hull. A
	# legacy mount with no _carrier_ids resolves the owner (local) instead.
	var fought: Array[int] = tv._instance_human_ids()
	if fought.is_empty() and owner >= 0:
		fought.append(owner)
	var local_pid: int = GameManager.local_peer_id
	var local_fought := false
	for pid: int in fought:
		var c: TUnit = tv._carrier_of(pid)
		# Hull as-is — no auto-repair anywhere except drydock (decision #7).
		var final_hull := clampf(c.hull if c != null else 0.2, 0.05, 1.0)
		if pid != local_pid:
			GameManager.apply_mission_outcome(final_hull, {}, pid)
			continue
		local_fought = true
		var is_owner: bool = pid == owner
		var outcome: String = tv._mission_state if is_owner \
			else ("success" if tv._end_local_won else "failure")
		var debrief := {
			"mission_type":    tv._mission.type_label() if tv._mission else "UNKNOWN",
			"sector_name":     WarStateManager.sectors[tv._mission.target_sector_idx].sector_name \
				if tv._mission else "—",
			"outcome":         outcome,
			"score_gained":    score_gained if is_owner else 0,
			"total_score":     GameManager.score,
			"pilot_reports":   reports.get("pilot_reports", []),
			"wing_reports":    reports.get("wing_reports", []),
			"sector_changes":  sector_changes,
			"supply_tier":     WarStateManager.supply_tier,
			"supply_tier_before": tier_before,
			"war_ticks":       WarStateManager.war_tick_count,
			"hull_pct_at_rtb": final_hull,
			"enemy_killed":    tv._enemy_killed_by_class.duplicate(),
			"friendly_killed": tv._friendly_killed_by_class.duplicate(),
		}
		# Hull as-is + debrief + save — local client only (no war tick, no
		# state change, no repair).
		GameManager.apply_mission_outcome(final_hull, debrief, pid)

	# The mission is over on the tick it resolves — not when (or whether) a
	# debrief is dismissed. This also covers hidden instances, which never show
	# an overlay.
	_clear_designated_mission()

	if local_fought and not tv._hidden:
		_show_debrief_overlay()


# Host the DebriefScreen via the Part 10 overlay manager. Display-only: the
# mission was already resolved and cleared by _resolve_mission, so dismissing
# just closes the overlay and leaves the player in the live sector.
func _show_debrief_overlay() -> void:
	var panel := DebriefScreenScene.instantiate()
	panel.dismissed.connect(_on_debrief_dismissed)
	tv.open_overlay(TV.OverlayKind.DEBRIEF, panel)


func _on_debrief_dismissed() -> void:
	tv.close_overlay()


# Clear the just-resolved mission: null the designation + _mission, mark the
# mission resolved, and despawn mission-only props (scan nodes, depots, station,
# escort / transport / convoy units, primary tag). Generic combatants — the
# ambient sector garrison and enemy carrier-launched wings — are LEFT in _units;
# the sector persists and stays live.
func _clear_designated_mission() -> void:
	var units: Dictionary = tv._units
	# Clear the OWNER's designation (§11.9) — only while it still points at this
	# objective, so a new designation the owner made mid-mission survives. An
	# ambient-sector resolution (no _mission, e.g. CARRIER DESTROYED in transit)
	# still drops the owner's pending designation, as before.
	var owner: int = tv._mission_owner_id()
	if owner >= 0:
		var co: Object = CampaignCmds.commander(owner)
		if co != null and (tv._mission == null \
				or int(co.designated_target_idx) == tv._mission.target_sector_idx):
			GameManager.clear_designation_for(owner)
	tv._mission = null
	tv._mission_owner = -1
	tv._mission_state = "resolved"
	tv._end_timer = 0.0

	# Despawn mission-prop units (station, depots, escort target, transports).
	# These are objective entities with no place in the persistent sector once the
	# mission is over; generic ambient combatants are preserved.
	var prop_ids: Dictionary = {}
	if tv._station_id >= 0:
		prop_ids[tv._station_id] = true
	for did in tv._depot_ids:
		prop_ids[did] = true
	if tv._escort_id >= 0:
		prop_ids[tv._escort_id] = true
	for tid in tv._logistic_transport_ids:
		prop_ids[tid] = true
	for tid in tv._resupply_transport_ids:
		prop_ids[tid] = true
	for pid in prop_ids:
		units.erase(pid)

	# Strip the primary-target tag from any surviving objective hull so the HUD
	# stops drawing the PRIMARY chip / jump-out ring; the unit itself stays as a
	# generic combatant.
	if tv._primary_id in units:
		var pu: TUnit = units[tv._primary_id]
		pu.is_primary_target = false

	# Zero the mission-prop trackers (their unit ids are now stale).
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
	tv._carrier_strike_reinforce_idx = 0
	tv._primary_id = -1
	tv._retreated = false
	tv.queue_redraw()
