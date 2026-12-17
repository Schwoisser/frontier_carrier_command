extends "res://tests/TestBase.gd"

# Co-located campaign battle — the strategic → tactical handoff (BattleSpec →
# TacticalView.begin_battle → BattleResult). The battle reuses the multiplayer
# N-carrier spawn (_spawn_match_carrier / _spawn_match_wings, _carrier_ids,
# per-peer wing offsets) with the spec's commanders standing in for NetManager's
# roster, WITHOUT a networked match being active. These tests drive the REAL
# TacticalView methods on a mounted scene (same shape as TestMultiplayerSim).
#
#   1. one carrier per commander, owner-tagged, on the right side; the local
#      human's carrier is _carrier_id and _local_team follows the spec,
#   2. same-side commanders' wings don't collide in _wing_index and resolve to
#      their OWN roster via _wing_data_for,
#   3. bot owners come from the roster (humans excluded),
#   4. side elimination ends the battle (local human dying alone does not),
#   5. the CommanderOutcome reports survival and roster-relative wing indices,
#   6. a bot carrier far from the enemy starts the in-system jump (WARP) through
#      the real _apply_command path,
#   7. MID-SESSION ARRIVAL (_sync_co_located_battle): a commander moving into the
#      human's sector after boot spawns into the running map — right owner/team,
#      existing units untouched, clear of other carriers, idempotent, joins a
#      running battle without moving roster slots, ends by side elimination, and
#      fires from both the strategic clock and the human's own travel jump.

const TacticalScene = preload("res://scenes/TacticalView.tscn")
const BattleSpecScript = preload("res://scripts/net/BattleSpec.gd")

const HUMAN := 0
const BOT_ALLY := 1_000_001
const BOT_FOE := 1_000_002


func _init() -> void:
	super("CampaignBattle")


func run() -> void:
	_test_spawns_one_carrier_per_commander()
	_test_same_side_wings_do_not_collide()
	_test_bot_owners_come_from_roster()
	_test_side_elimination_ends_battle()
	_test_commander_outcome()
	_test_bot_carrier_warps_toward_far_enemy()
	_test_arrival_spawns_into_running_map()
	_test_arrival_twice_does_not_duplicate()
	_test_lone_ally_arrival_does_not_start_battle()
	_test_arrival_joins_active_battle()
	_test_arrival_battle_ends_on_elimination()
	_test_arrival_via_strategic_clock()
	_test_arrival_via_travel_jump()


func _seats() -> Array:
	return [
		{"peer_id": HUMAN,    "side": 0, "is_bot": false, "name": "HUMAN"},
		{"peer_id": BOT_ALLY, "side": 0, "is_bot": true,  "name": "ALLY"},
		{"peer_id": BOT_FOE,  "side": 1, "is_bot": true,  "name": "FOE"},
	]


func _spec() -> Object:
	var spec = BattleSpecScript.new()
	spec.sector_idx = 0
	spec.match_seed = 4242
	for seat: Dictionary in _seats():
		var cs = BattleSpecScript.CommanderSpec.new()
		cs.owner_id = int(seat["peer_id"])
		cs.team = int(seat["side"])
		cs.is_bot = bool(seat["is_bot"])
		cs.is_local_human = not cs.is_bot and cs.owner_id == GameManager.local_peer_id
		spec.commanders.append(cs)
	return spec


func _mount() -> Node:
	GameManager.local_peer_id = HUMAN
	GameManager.start_multi_commander_campaign(18, 4242, _seats())
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	v.begin_battle(_spec())   # before _ready → _spawn_all consumes the roster
	(Engine.get_main_loop() as SceneTree).root.add_child(v)
	return v


func _unmount(v: Node) -> void:
	(Engine.get_main_loop() as SceneTree).root.remove_child(v)
	v.free()


func _test_spawns_one_carrier_per_commander() -> void:
	var v := _mount()
	ok("not a networked match", not v._mp_active())
	for pid: int in [HUMAN, BOT_ALLY, BOT_FOE]:
		ok("carrier for owner %d" % pid, v._carrier_ids.has(pid))
	var foe = v._units[v._carrier_ids[BOT_FOE]]
	var ally = v._units[v._carrier_ids[BOT_ALLY]]
	eq("foe carrier on team 1", int(foe.team), 1)
	eq("ally carrier on team 0", int(ally.team), 0)
	eq("local carrier is the human's", v._carrier_id, int(v._carrier_ids[HUMAN]))
	eq("local team from spec", v._local_team, 0)
	ok("same-side carriers spread apart",
		(v._units[v._carrier_ids[HUMAN]].position - ally.position).length() > 100.0)
	_unmount(v)


func _test_same_side_wings_do_not_collide() -> void:
	var v := _mount()
	var idx_by_owner := {HUMAN: {}, BOT_ALLY: {}}
	var bot_wing = null
	for u in v._units.values():
		if u.is_wing and idx_by_owner.has(u.owner_peer_id):
			idx_by_owner[u.owner_peer_id][u.wing_idx] = true
			if u.owner_peer_id == BOT_ALLY and bot_wing == null:
				bot_wing = u
	ok("human has wings", not (idx_by_owner[HUMAN] as Dictionary).is_empty())
	ok("ally has wings", not (idx_by_owner[BOT_ALLY] as Dictionary).is_empty())
	var overlap := false
	for widx in idx_by_owner[HUMAN]:
		if (idx_by_owner[BOT_ALLY] as Dictionary).has(widx):
			overlap = true
	ok("same-side wing_idx namespaces are disjoint", not overlap)
	if bot_wing != null:
		var expected = GameManager.player(BOT_ALLY).wings[bot_wing.roster_idx]
		ok("bot wing resolves to the bot's own roster", v._wing_data_for(bot_wing) == expected)
	_unmount(v)


func _test_bot_owners_come_from_roster() -> void:
	var v := _mount()
	var owners: Array = v._bot_owner_ids()
	owners.sort()
	eq("bot owners are the two bots", owners, [BOT_ALLY, BOT_FOE])
	_unmount(v)


func _test_side_elimination_ends_battle() -> void:
	var v := _mount()
	for i in 5:
		v.sim_step_once()
	# Local human's carrier alone dying does not end it — the ally fights on.
	v._units[v._carrier_ids[HUMAN]].hull = 0.0
	for i in 5:
		v.sim_step_once()
	ok("battle continues while an ally carrier lives", v._battle_active)
	# Kill the enemy side.
	v._units[v._carrier_ids[BOT_FOE]].hull = 0.0
	for i in 5:
		v.sim_step_once()
	ok("battle ended once team 1 is gone", not v._battle_active)
	eq("local side won", v._mission_state, "success")
	_unmount(v)


func _test_commander_outcome() -> void:
	var v := _mount()
	v._units[v._carrier_ids[BOT_FOE]].hull = 0.0
	var spec = v._battle_roster
	var human_out = v._mission_resolver._build_commander_outcome(spec.commanders[0], 0)
	var foe_out = v._mission_resolver._build_commander_outcome(spec.commanders[2], 0)
	ok("human survived", human_out.survived)
	eq("winner banks tier 2", int(human_out.objective_outcome_tier), 2)
	ok("foe did not survive", not foe_out.survived)
	eq("loser banks tier 0", int(foe_out.objective_outcome_tier), 0)
	var roster_size: int = GameManager.player(BOT_ALLY).wings.size()
	var ally_out = v._mission_resolver._build_commander_outcome(spec.commanders[1], 0)
	var in_range: bool = not ally_out.wings_surviving.is_empty()
	for w: Dictionary in ally_out.wings_surviving:
		if int(w["wing_idx"]) < 0 or int(w["wing_idx"]) >= roster_size:
			in_range = false
	ok("ally wing writeback uses roster-relative indices", in_range)
	_unmount(v)


func _test_bot_carrier_warps_toward_far_enemy() -> void:
	var v := _mount()
	var foe = v._units[v._carrier_ids[BOT_FOE]]
	var human = v._units[v._carrier_ids[HUMAN]]
	var ally = v._units[v._carrier_ids[BOT_ALLY]]
	# Put the two sides far apart so the jump rule fires on the first cadence tick.
	human.position = Vector2(1000, 1000)
	ally.position = Vector2(1200, 1200)
	foe.position = Vector2(1000 + 6000, 1000)
	while v._sim_tick < 30:
		v.sim_step_once()
	ok("bot foe carrier is channeling a jump", foe.insys_jump_remaining > 0.0)
	ok("bot foe jumps toward the enemy side", foe.insys_jump_dest.x < foe.position.x)
	_unmount(v)


# ── Mid-session arrival ─────────────────────────────────────────────────────

# Mount with NO pre-set roster: the human boots alone (bots start in other
# sectors), exactly the state a mid-session arrival interrupts.
func _mount_solo() -> Node:
	GameManager.local_peer_id = HUMAN
	GameManager.start_multi_commander_campaign(18, 4242, _seats())
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	(Engine.get_main_loop() as SceneTree).root.add_child(v)
	return v


func _move_to_human(pid: int) -> void:
	GameManager.player(pid).current_sector_idx = int(GameManager.current_sector_idx)


func _snapshot_ids(v: Node) -> Dictionary:
	var out: Dictionary = {}
	for id: int in v._units:
		out[id] = v._units[id].position
	return out


func _count_carriers_of(v: Node, pid: int) -> int:
	var n: int = 0
	for u in v._units.values():
		if u.is_carrier and u.owner_peer_id == pid:
			n += 1
	return n


func _test_arrival_spawns_into_running_map() -> void:
	var v := _mount_solo()
	ok("precondition: boot was not a battle", not v._battle_active)
	ok("precondition: foe not on the map", not v._carrier_ids.has(BOT_FOE))
	var before: Dictionary = _snapshot_ids(v)
	var human_carrier: int = v._carrier_id
	_move_to_human(BOT_FOE)
	v._sync_co_located_battle()
	ok("arrival starts the battle", v._battle_active)
	ok("arrival carrier spawned", v._carrier_ids.has(BOT_FOE))
	var foe = v._units[v._carrier_ids[BOT_FOE]]
	eq("arrival owner", int(foe.owner_peer_id), BOT_FOE)
	eq("arrival team", int(foe.team), 1)
	var foe_wings: int = 0
	for u in v._units.values():
		if u.is_wing and u.owner_peer_id == BOT_FOE:
			foe_wings += 1
			if u.team != 1:
				ok("arrival wing on team 1", false)
	ok("arrival wings spawned", foe_wings > 0)
	var untouched := true
	for id: int in before:
		if not v._units.has(id) or v._units[id].position != before[id]:
			untouched = false
	ok("existing units untouched", untouched)
	eq("local carrier unchanged", v._carrier_id, human_carrier)
	eq("human keeps roster slot 0", v._peer_wing_offset(HUMAN), 0)
	var clear := true
	for u in v._units.values():
		if u.is_carrier and u.id != foe.id and u.hull > 0.0 \
				and u.position.distance_to(foe.position) < v.ARRIVAL_CLEARANCE:
			clear = false
	ok("arrival clear of other carriers", clear)
	ok("foe is a bot owner now", v._bot_owner_ids().has(BOT_FOE))
	_unmount(v)


func _test_arrival_twice_does_not_duplicate() -> void:
	var v := _mount_solo()
	_move_to_human(BOT_FOE)
	v._sync_co_located_battle()
	var n_units: int = v._units.size()
	var roster_size: int = v._battle_roster.commanders.size()
	v._sync_co_located_battle()
	eq("one foe carrier", _count_carriers_of(v, BOT_FOE), 1)
	eq("no units added on repeat", v._units.size(), n_units)
	eq("roster unchanged on repeat", v._battle_roster.commanders.size(), roster_size)
	_unmount(v)


func _test_lone_ally_arrival_does_not_start_battle() -> void:
	var v := _mount_solo()
	var n_units: int = v._units.size()
	_move_to_human(BOT_ALLY)
	v._sync_co_located_battle()
	ok("same-side arrival alone is no battle", not v._battle_active)
	eq("same-side arrival alone spawns nothing", v._units.size(), n_units)
	# An enemy turning up later starts the battle and brings the waiting ally in.
	_move_to_human(BOT_FOE)
	v._sync_co_located_battle()
	ok("battle once both sides are here", v._battle_active)
	eq("one ally carrier", _count_carriers_of(v, BOT_ALLY), 1)
	eq("one foe carrier", _count_carriers_of(v, BOT_FOE), 1)
	_unmount(v)


func _test_arrival_joins_active_battle() -> void:
	var v := _mount_solo()
	_move_to_human(BOT_FOE)
	v._sync_co_located_battle()
	var foe_offset: int = v._peer_wing_offset(BOT_FOE)
	var foe_carrier: int = int(v._carrier_ids[BOT_FOE])
	_move_to_human(BOT_ALLY)
	v._sync_co_located_battle()
	ok("battle still active", v._battle_active)
	eq("ally joined", _count_carriers_of(v, BOT_ALLY), 1)
	eq("ally on team 0", int(v._units[v._carrier_ids[BOT_ALLY]].team), 0)
	eq("foe roster slot did not move", v._peer_wing_offset(BOT_FOE), foe_offset)
	eq("foe carrier untouched", int(v._carrier_ids[BOT_FOE]), foe_carrier)
	var foe_idx: Dictionary = {}
	var overlap := false
	for u in v._units.values():
		if u.is_wing and u.owner_peer_id == BOT_FOE:
			foe_idx[u.wing_idx] = true
	for u in v._units.values():
		if u.is_wing and u.owner_peer_id == BOT_ALLY and foe_idx.has(u.wing_idx):
			overlap = true
	ok("joiner wing_idx disjoint from foe", not overlap)
	_unmount(v)


func _test_arrival_battle_ends_on_elimination() -> void:
	var v := _mount_solo()
	_move_to_human(BOT_FOE)
	v._sync_co_located_battle()
	v._units[v._carrier_ids[BOT_FOE]].hull = 0.0
	for i in 5:
		v.sim_step_once()
	ok("arrival battle ended", not v._battle_active)
	eq("local side won", v._mission_state, "success")
	ok("result written back to the foe commander",
		GameManager.player(BOT_FOE).carrier_hull_pct <= 0.0)
	# The beaten foe is still in the sector — it must not re-spawn.
	v._sync_co_located_battle()
	eq("dead foe not re-spawned", _count_carriers_of(v, BOT_FOE), 1)
	ok("no second battle from the dead foe", not v._battle_active)
	_unmount(v)


func _test_arrival_via_strategic_clock() -> void:
	var v := _mount_solo()
	_move_to_human(BOT_FOE)
	var interval: int = StrategicConductor.STRATEGIC_TICK_INTERVAL
	while v._sim_tick < interval - 1:
		v.sim_step_once()
	ok("nothing before the strategic round", not v._carrier_ids.has(BOT_FOE))
	v.sim_step_once()
	ok("strategic round spawns the arrival", v._carrier_ids.has(BOT_FOE))
	ok("strategic round starts the battle", v._battle_active)
	_unmount(v)


func _test_arrival_via_travel_jump() -> void:
	var v := _mount_solo()
	var here: int = int(GameManager.current_sector_idx)
	var dest: int = -1
	for nb: int in WarStateManager.sectors[here].adjacent_indices:
		if GameManager.commanders_in_sector(nb).is_empty():
			dest = nb
			break
	ok("precondition: an empty neighbour exists", dest >= 0)
	if dest < 0:
		_unmount(v)
		return
	GameManager.player(BOT_FOE).current_sector_idx = dest
	v._sector_lifecycle._load_sector(dest)
	ok("travel into an occupied sector spawns its commander", v._carrier_ids.has(BOT_FOE))
	ok("travel into an occupied sector starts the battle", v._battle_active)
	eq("battle is for the destination", int(v._battle_roster.sector_idx), dest)
	_unmount(v)
