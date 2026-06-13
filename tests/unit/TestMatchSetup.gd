extends "res://tests/TestBase.gd"

# Multi-commander match-setup boot (M1). Asserts start_multi_commander_campaign
# maps the shared seat array onto the PlayerState registry correctly, places each
# commander on a side-appropriate sector, and is deterministic for a fixed seed.

const SEED := 12345
const SECTORS := 18


func _init() -> void:
	super("MatchSetup")


func run() -> void:
	_test_seat_to_playerstate_mapping()
	_test_distinct_rosters()
	_test_deterministic_placement()
	_test_local_human_mirrors_flat_fields()


func _make_gm() -> Node:
	return load("res://scripts/autoloads/GameManager.gd").new()


func _seats() -> Array:
	# 2 friendly (1 human + 1 bot) vs 2 enemy bots.
	return [
		{"peer_id": 0,       "side": 0, "team": 0, "is_bot": false, "name": "COMMANDER"},
		{"peer_id": 1000000, "side": 0, "team": 0, "is_bot": true,  "name": "BOT 1"},
		{"peer_id": 1000001, "side": 1, "team": 1, "is_bot": true,  "name": "BOT 2"},
		{"peer_id": 1000002, "side": 1, "team": 1, "is_bot": true,  "name": "BOT 3"},
	]


func _test_seat_to_playerstate_mapping() -> void:
	var gm: Node = _make_gm()
	gm.local_peer_id = 0
	gm.start_multi_commander_campaign(SECTORS, SEED, _seats())

	eq("4 commanders registered", gm.commanders().size(), 4)
	eq("2 friendly commanders", gm.friendly_commanders().size(), 2)
	eq("2 enemy commanders", gm.enemy_commanders().size(), 2)

	var human: PlayerState = gm.player(0)
	eq("human side 0", human.side, 0)
	eq("human team 0", human.team, 0)
	ok("human not a bot", not human.is_bot)
	eq("human commander_id mirrors peer_id", human.commander_id, 0)
	eq("human name", human.display_name, "COMMANDER")

	var bot: PlayerState = gm.player(1000002)
	eq("enemy bot side 1", bot.side, 1)
	ok("enemy bot is_bot", bot.is_bot)
	eq("enemy bot commander_id", bot.commander_id, 1000002)
	gm.free()


func _test_distinct_rosters() -> void:
	var gm: Node = _make_gm()
	gm.local_peer_id = 0
	gm.start_multi_commander_campaign(SECTORS, SEED, _seats())

	var human: PlayerState = gm.player(0)
	var bot: PlayerState = gm.player(1000000)
	ok("human has a roster", human.wings.size() > 0)
	ok("bot has a roster", bot.wings.size() > 0)
	# Same airframe loadout, but distinct pilots (seed salted by peer_id).
	var human_cs: String = human.wings[0].pilot.callsign
	var bot_cs: String = bot.wings[0].pilot.callsign
	ok("rosters seeded distinctly (lead callsign differs or names differ)",
		human_cs != bot_cs or human.wings[0].pilot.pilot_name != bot.wings[0].pilot.pilot_name)
	ok("commander has a default deploy set", human.deployed_wing_indices.size() > 0)
	gm.free()


func _test_deterministic_placement() -> void:
	var gm_a: Node = _make_gm()
	gm_a.local_peer_id = 0
	gm_a.start_multi_commander_campaign(SECTORS, SEED, _seats())
	var pos_a := _positions(gm_a)
	gm_a.free()

	var gm_b: Node = _make_gm()
	gm_b.local_peer_id = 0
	gm_b.start_multi_commander_campaign(SECTORS, SEED, _seats())
	var pos_b := _positions(gm_b)
	gm_b.free()

	eq("placement is deterministic across boots (same seed)", pos_a, pos_b)

	# First commander on each side anchors at HQ / enemy origin.
	eq("friendly human anchors at HQ", int(pos_a[0]), WarStateManager.hq_index())
	# The enemy-origin index is recomputed off the freshly-(re)started campaign.
	ok("enemy bot 2 placed on a valid sector",
		int(pos_a[1000001]) >= 0 and int(pos_a[1000001]) < SECTORS)


func _positions(gm: Node) -> Dictionary:
	var out: Dictionary = {}
	for ps in gm.commanders():
		out[ps.peer_id] = ps.current_sector_idx
	return out


func _test_local_human_mirrors_flat_fields() -> void:
	var gm: Node = _make_gm()
	gm.local_peer_id = 0
	gm.start_multi_commander_campaign(SECTORS, SEED, _seats())
	var human: PlayerState = gm.player(0)
	eq("flat current_sector_idx mirrors local commander",
		gm.current_sector_idx, human.current_sector_idx)
	eq("flat wings mirror local commander roster",
		gm.wings.size(), human.wings.size())
	eq("WarStateManager occupied sector mirrors local human",
		WarStateManager.current_sector_idx, gm.current_sector_idx)
	gm.free()
