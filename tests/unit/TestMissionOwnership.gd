extends "res://tests/TestBase.gd"

# Missions per commander (specs/multiplayer-plan.md §11.9 hazards 1-3). A
# sector instance runs ONE objective, owned by ONE commander; the sim resolves
# and credits it without reference to which human is local. These tests drive
# the REAL TacticalView on a mounted multi-commander map (same shape as
# TestCampaignBattle / TestCampaignCommands):
#
#   1. selection rule — two humans designate the same sector with different
#      missions: the lowest-owner-id human who is IN the sector wins, and the
#      pick is identical whichever human is local,
#   2. CampaignCommands.designate keeps the full MissionData for a remote
#      commander; the local designation is mirrored into the registry,
#   3. resolution on the sim tick credits the OWNER (score, missions_succeeded,
#      hull), not the local player, and clears the owner's designation only,
#   4. resolution completes without the debrief ever being dismissed (and with
#      no overlay at all in a hidden instance),
#   5. an ally's carrier dying does not fail someone else's objective; the
#      owner's does — whichever of them is local,
#   6. a PvP battle's sim outcome is the owner's side on every client; only the
#      banner colour follows the local side,
#   7. auto-scramble launches the damaged carrier's OWN wings,
#   8. resupply is per commander: the transport is owner-stamped, steers to and
#      docks with that commander's carrier, and refills that commander.

const TacticalScene = preload("res://scenes/TacticalView.tscn")
const BattleSpecScript = preload("res://scripts/net/BattleSpec.gd")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")

const HUMAN_A := 0          # lowest owner id — owns a shared target sector
const HUMAN_B := 7
const BOT_FOE := 1_000_002

var _sector: int = -1


func _init() -> void:
	super("MissionOwnership")


func run() -> void:
	_test_selection_rule_independent_of_local()
	_test_selection_skips_absent_and_off_target()
	_test_designate_stores_remote_mission()
	_test_success_credits_owner_not_local()
	_test_resolution_without_dismiss()
	_test_hidden_instance_resolves_without_overlay()
	_test_ally_vs_owner_carrier_death()
	_test_pvp_outcome_is_owner_relative()
	_test_scramble_launches_owner_wings()
	_test_resupply_acts_on_caller()
	GameManager.local_peer_id = 0


# ---------------------------------------------------------------------------
# Fixture
# ---------------------------------------------------------------------------

# Two humans (B on `b_side`) plus, optionally, a bot foe so a side-1 commander
# exists for the battle spawn.
func _seats(b_side: int, with_foe: bool) -> Array:
	var seats: Array = [
		{"peer_id": HUMAN_A, "side": 0, "is_bot": false, "name": "ALPHA"},
		{"peer_id": HUMAN_B, "side": b_side, "is_bot": false, "name": "BRAVO"},
	]
	if with_foe:
		seats.append({"peer_id": BOT_FOE, "side": 1, "is_bot": true, "name": "FOE"})
	return seats


# Fresh campaign with `local_pid` as the local human; both humans placed in the
# same (HQ) sector.
func _setup(local_pid: int, b_side: int = 0, with_foe: bool = true) -> void:
	GameManager.local_peer_id = local_pid
	GameManager.start_multi_commander_campaign(18, 4242, _seats(b_side, with_foe))
	_sector = WarStateManager.hq_index()
	for pid: int in [HUMAN_A, HUMAN_B]:
		_place(pid, _sector)
	GameManager.push_local_to_state(local_pid)


func _place(pid: int, sector_idx: int) -> void:
	GameManager.player(pid).current_sector_idx = sector_idx
	if pid == GameManager.local_peer_id:
		GameManager.current_sector_idx = sector_idx
		WarStateManager.set_current_sector(sector_idx)


# Give `pid` a designation of `mtype` on `target` — flat fields for the local
# commander, the PlayerState otherwise (what CampaignCommands.designate does).
func _designate(pid: int, mtype: MissionData.MissionType, target: int) -> MissionData:
	var m := MissionData.new()
	m.mission_type = mtype
	m.target_sector_idx = target
	m.difficulty = 1
	if pid == GameManager.local_peer_id:
		GameManager.designate_mission(m)
	else:
		var ps: PlayerState = GameManager.player(pid)
		ps.designated_mission = m
		ps.designated_target_idx = target
		ps.designated_mission_type = int(mtype)
	return m


func _spec(b_side: int, with_foe: bool) -> Object:
	var spec = BattleSpecScript.new()
	spec.sector_idx = _sector
	spec.match_seed = 4242
	for seat: Dictionary in _seats(b_side, with_foe):
		var cs = BattleSpecScript.CommanderSpec.new()
		cs.owner_id = int(seat["peer_id"])
		cs.team = int(seat["side"])
		cs.is_bot = bool(seat["is_bot"])
		cs.display_name = String(seat["name"])
		cs.is_local_human = not cs.is_bot and cs.owner_id == GameManager.local_peer_id
		spec.commanders.append(cs)
	return spec


func _mount(b_side: int = 0, with_foe: bool = true) -> Node:
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	v.begin_battle(_spec(b_side, with_foe))   # before _ready → one carrier per commander
	(Engine.get_main_loop() as SceneTree).root.add_child(v)
	return v


func _unmount(v: Node) -> void:
	(Engine.get_main_loop() as SceneTree).root.remove_child(v)
	v.free()


func _as(cmd, pid: int):
	cmd.peer_id = pid
	return cmd


func _carrier(v: Node, pid: int):
	return v._units.get(int(v._carrier_ids.get(pid, -1)))


# Drive the end-of-mission banner straight into resolution on the next tick.
func _resolve_now(v: Node, success: bool) -> void:
	v._end_mission("TEST OUTCOME", success)
	v._end_timer = 0.0
	v.sim_step_once()


# Every live craft of `owner`'s first wing, docked and rearmed (ready to scramble).
func _dock_first_wing(v: Node, owner: int) -> int:
	var widx := -1
	for u in v._units.values():
		if u.is_wing and u.owner_peer_id == owner and u.hull > 0.0:
			widx = u.wing_idx
			break
	for u in v._units.values():
		if u.is_wing and u.wing_idx == widx and u.owner_peer_id == owner:
			u.docked = true
			u.dock_timer = 0.0
			u.hull = 1.0
	return widx


func _wing_docked(v: Node, owner: int, widx: int) -> bool:
	for u in v._units.values():
		if u.is_wing and u.wing_idx == widx and u.owner_peer_id == owner \
				and u.craft_idx == 0:
			return u.docked
	return false


# ---------------------------------------------------------------------------
# 1. Selection rule
# ---------------------------------------------------------------------------

func _test_selection_rule_independent_of_local() -> void:
	var picks: Array = []
	for local_pid: int in [HUMAN_A, HUMAN_B]:
		_setup(local_pid)
		_designate(HUMAN_A, MissionData.MissionType.STRIKE, _sector)
		_designate(HUMAN_B, MissionData.MissionType.CARRIER_STRIKE, _sector)
		var v := _mount()
		ok("local %d: mission adopted" % local_pid, v._mission != null)
		eq("local %d: lowest-id human owns it" % local_pid, v._mission_owner, HUMAN_A)
		if v._mission != null:
			picks.append(int(v._mission.mission_type))
		_unmount(v)
	eq("same pick whichever human is local", picks,
		[int(MissionData.MissionType.STRIKE), int(MissionData.MissionType.STRIKE)])


func _test_selection_skips_absent_and_off_target() -> void:
	# A designates elsewhere — B's designation on this sector wins.
	for local_pid: int in [HUMAN_A, HUMAN_B]:
		_setup(local_pid)
		var other: int = WarStateManager.enemy_origin_index()
		_designate(HUMAN_A, MissionData.MissionType.STRIKE, other)
		_designate(HUMAN_B, MissionData.MissionType.CARRIER_STRIKE, _sector)
		var v := _mount()
		eq("local %d: off-target designation skipped" % local_pid, v._mission_owner, HUMAN_B)
		ok("local %d: B's mission adopted" % local_pid, v._mission != null
			and v._mission.mission_type == MissionData.MissionType.CARRIER_STRIKE)
		_unmount(v)
	# A designates THIS sector but is not in it — absent commanders never own it.
	_setup(HUMAN_B)
	var away: int = WarStateManager.enemy_origin_index()
	_place(HUMAN_A, away)
	_designate(HUMAN_A, MissionData.MissionType.STRIKE, _sector)
	_designate(HUMAN_B, MissionData.MissionType.CARRIER_STRIKE, _sector)
	var v2 := _mount()
	eq("absent lower-id commander skipped", v2._mission_owner, HUMAN_B)
	_unmount(v2)


func _test_designate_stores_remote_mission() -> void:
	_setup(HUMAN_A)
	var v := _mount()
	var cands: Array[MissionData] = CampaignCmds.mission_candidates(0)
	ok("side-0 candidates exist", not cands.is_empty())
	if cands.is_empty():
		_unmount(v)
		return
	var pick: MissionData = cands[0]
	v._apply_command(_as(CommandDataScript.designate_mission(
		pick.target_sector_idx, int(pick.mission_type)), HUMAN_B))
	var ps_b: PlayerState = GameManager.player(HUMAN_B)
	ok("remote commander keeps the MissionData", ps_b.designated_mission != null)
	if ps_b.designated_mission != null:
		eq("remote MissionData target", ps_b.designated_mission.target_sector_idx,
			pick.target_sector_idx)
	v._apply_command(_as(CommandDataScript.designate_mission(
		pick.target_sector_idx, int(pick.mission_type)), HUMAN_A))
	ok("local designation mirrored into the registry",
		GameManager.player(HUMAN_A).designated_mission == GameManager.designated_mission
		and GameManager.designated_mission != null)
	GameManager.clear_designation()
	ok("local clear mirrored into the registry",
		GameManager.player(HUMAN_A).designated_mission == null)
	_unmount(v)


# ---------------------------------------------------------------------------
# 2. Resolution + credit
# ---------------------------------------------------------------------------

func _test_success_credits_owner_not_local() -> void:
	_setup(HUMAN_B)   # B is local; A (lowest id) owns the objective
	_designate(HUMAN_A, MissionData.MissionType.STRIKE, _sector)
	_designate(HUMAN_B, MissionData.MissionType.CARRIER_STRIKE, _sector)
	var v := _mount()
	eq("owner is A", v._mission_owner_id(), HUMAN_A)
	var ps_a: PlayerState = GameManager.player(HUMAN_A)
	var a_score: int = ps_a.score
	var a_won: int = ps_a.missions_succeeded
	var b_score: int = GameManager.score
	var b_won: int = GameManager.missions_succeeded
	_carrier(v, HUMAN_A).hull = 0.6
	_carrier(v, HUMAN_B).hull = 0.8
	_resolve_now(v, true)
	eq("resolved on the sim tick", v._mission_state, "resolved")
	eq("owner credited score", ps_a.score, a_score + 100)
	eq("owner credited missions_succeeded", ps_a.missions_succeeded, a_won + 1)
	eq("local player NOT credited score", GameManager.score, b_score)
	eq("local player NOT credited missions", GameManager.missions_succeeded, b_won)
	approx("owner hull recorded on its PlayerState", ps_a.carrier_hull_pct, 0.6)
	approx("local hull recorded on the flat fields", GameManager.carrier_hull_pct, 0.8)
	ok("owner designation cleared", ps_a.designated_mission == null)
	ok("local (non-owner) designation untouched", GameManager.designated_mission != null)
	eq("local debrief shows no score of its own",
		int(GameManager.debrief_data.get("score_gained", -1)), 0)
	_unmount(v)


func _test_resolution_without_dismiss() -> void:
	_setup(HUMAN_A)
	_designate(HUMAN_A, MissionData.MissionType.STRIKE, _sector)
	var v := _mount()
	var score_before: int = GameManager.score
	_resolve_now(v, true)
	eq("mission resolved", v._mission_state, "resolved")
	ok("mission cleared", v._mission == null)
	ok("debrief overlay up (display only)", v._overlay_active())
	eq("owner (local) credited", GameManager.score, score_before + 100)
	ok("owner designation cleared", GameManager.designated_mission == null)
	eq("debrief payload outcome", String(GameManager.debrief_data.get("outcome", "")), "success")
	# Ticking on with the overlay never dismissed must not re-resolve.
	var score_after: int = GameManager.score
	v._end_timer = 0.0
	v.sim_step_once()
	eq("no double resolution", GameManager.score, score_after)
	v.close_overlay()
	eq("dismissing changes nothing", v._mission_state, "resolved")
	_unmount(v)


func _test_hidden_instance_resolves_without_overlay() -> void:
	_setup(HUMAN_A)
	_designate(HUMAN_A, MissionData.MissionType.STRIKE, _sector)
	var v := _mount()
	v._hidden = true
	var score_before: int = GameManager.score
	_resolve_now(v, true)
	eq("hidden instance resolved", v._mission_state, "resolved")
	ok("no overlay in a hidden instance", not v._overlay_active())
	eq("owner still credited", GameManager.score, score_before + 100)
	_unmount(v)


# ---------------------------------------------------------------------------
# 3. Owner-relative carrier logic
# ---------------------------------------------------------------------------

func _test_ally_vs_owner_carrier_death() -> void:
	for local_pid: int in [HUMAN_A, HUMAN_B]:
		_setup(local_pid)
		_designate(HUMAN_A, MissionData.MissionType.STRIKE, _sector)
		var v := _mount()
		v._battle_active = false   # run the mission ladder, not the battle terminator
		_carrier(v, HUMAN_B).hull = 0.0
		v._check_mission()
		eq("local %d: ally carrier lost, mission goes on" % local_pid, v._mission_state, "active")
		_carrier(v, HUMAN_A).hull = 0.0
		v._check_mission()
		eq("local %d: owner carrier lost fails it" % local_pid, v._mission_state, "failure")
		eq("local %d: failure label" % local_pid, v._end_label, "CARRIER DESTROYED")
		_unmount(v)


func _test_pvp_outcome_is_owner_relative() -> void:
	var states: Array = []
	var banners: Array = []
	for local_pid: int in [HUMAN_A, HUMAN_B]:
		_setup(local_pid, 1, false)   # A side 0 vs B side 1, no bots
		var v := _mount(1, false)
		ok("local %d: battle live" % local_pid, v._battle_active)
		_carrier(v, HUMAN_B).hull = 0.0
		v._check_mission()
		states.append(v._mission_state)
		banners.append(v._end_local_won)
		_unmount(v)
	eq("sim outcome identical on both clients (owner A's side won)", states,
		["success", "success"])
	eq("banner follows the local side", banners, [true, false])


func _test_scramble_launches_owner_wings() -> void:
	_setup(HUMAN_A)
	var v := _mount()
	var a_wing: int = _dock_first_wing(v, HUMAN_A)
	var b_wing: int = _dock_first_wing(v, HUMAN_B)
	ok("both commanders have a wing", a_wing >= 0 and b_wing >= 0)
	_carrier(v, HUMAN_B).hull = 0.9   # B (not local) takes damage
	v.sim_step_once()
	ok("damaged carrier's own wing scrambled", not _wing_docked(v, HUMAN_B, b_wing))
	ok("other commander's wing stays docked", _wing_docked(v, HUMAN_A, a_wing))
	_unmount(v)


func _test_resupply_acts_on_caller() -> void:
	_setup(HUMAN_A)
	var v := _mount()
	GameManager.fuel = 0.3
	GameManager.push_local_to_state(HUMAN_A)
	var ps_b: PlayerState = GameManager.player(HUMAN_B)
	ps_b.fuel = 0.2
	ok("B may call resupply here", v._can_call_resupply(HUMAN_B))
	v._apply_command(_as(CommandDataScript.call_resupply(), HUMAN_B))
	ok("run recorded for B", v._resupply_runs.has(HUMAN_B))
	ok("B's call is one per visit", not v._can_call_resupply(HUMAN_B))
	ok("A's call is still open", v._can_call_resupply(HUMAN_A))
	var run: Dictionary = v._resupply_runs.get(HUMAN_B, {})
	var t = v._units.get(int(run.get("transport", -1)))
	ok("transport spawned", t != null)
	if t == null:
		_unmount(v)
		return
	eq("transport owner-stamped", int(t.owner_peer_id), HUMAN_B)
	ok("transport steers to B's carrier", v._carrier_for(t) == _carrier(v, HUMAN_B))
	t.position = _carrier(v, HUMAN_B).position
	v.sim_step_once()
	approx("B's stores refilled", ps_b.fuel, 1.0)
	approx("local stores untouched", GameManager.fuel, 0.3)
	ok("B's run marked done", bool(v._resupply_runs[HUMAN_B]["done"]))
	ok("transport removed after docking", not v._units.has(t.id))
	_unmount(v)
