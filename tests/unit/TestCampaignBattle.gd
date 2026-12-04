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
#      the real _apply_command path.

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
	var human_out = v._build_commander_outcome(spec.commanders[0], 0)
	var foe_out = v._build_commander_outcome(spec.commanders[2], 0)
	ok("human survived", human_out.survived)
	eq("winner banks tier 2", int(human_out.objective_outcome_tier), 2)
	ok("foe did not survive", not foe_out.survived)
	eq("loser banks tier 0", int(foe_out.objective_outcome_tier), 0)
	var roster_size: int = GameManager.player(BOT_ALLY).wings.size()
	var ally_out = v._build_commander_outcome(spec.commanders[1], 0)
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
