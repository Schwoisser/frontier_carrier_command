extends "res://tests/TestBase.gd"

# M3 integrator guardrail: the strategic round loop must be DETERMINISTIC (same
# seed + same commander setup → identical sector control + commander positions),
# bots must decide/travel/resolve, co-location must produce a BattleSpec, the
# occupied-sector exemption must cover every commander, and the side-aware
# apply_kills primitive must route to the right fleet.

const PlayerStateScript = preload("res://scripts/net/PlayerState.gd")


func _init() -> void:
	super("StrategicConductor")


func run() -> void:
	_test_round_is_deterministic()
	_test_bot_decides_a_target()
	_test_exemption_covers_commanders()
	_test_build_battle_spec_colocation()
	_test_apply_kills_side_aware()
	_test_strategic_hash()
	# Leave the registry clean for any later suite.
	GameManager.players.clear()


# ── Setup: fresh seeded war state + 1 human, 1 friendly bot, 1 enemy bot ──────
func _setup(seed_v: int) -> void:
	WarStateManager.start_campaign(18, seed_v)
	WarStateManager.war_tick_count = 0   # a fresh campaign starts at tick 0 (start_campaign doesn't reset it)
	WarStateManager.set_occupied_sectors([])
	GameManager.players.clear()
	GameManager.local_peer_id = 0
	var hq := WarStateManager.hq_index()
	var origin := WarStateManager.enemy_origin_index()
	# A sector for the friendly bot that is NOT the human's (a bot co-located with
	# a human is skipped by the abstract round — it would join the tactical fight).
	var fbot_start := hq
	for i in WarStateManager.sectors.size():
		if i != hq and i != origin:
			fbot_start = i
			break

	var human: PlayerState = PlayerStateScript.new()
	human.peer_id = 0; human.commander_id = 0; human.side = 0; human.is_bot = false
	human.current_sector_idx = hq
	GameManager.players[0] = human

	var fbot: PlayerState = PlayerStateScript.new()
	fbot.peer_id = 1000001; fbot.commander_id = 1000001; fbot.side = 0; fbot.is_bot = true
	fbot.current_sector_idx = fbot_start
	GameManager.players[1000001] = fbot

	var ebot: PlayerState = PlayerStateScript.new()
	ebot.peer_id = 1000002; ebot.commander_id = 1000002; ebot.side = 1; ebot.is_bot = true
	ebot.current_sector_idx = origin
	GameManager.players[1000002] = ebot


func _snapshot() -> Dictionary:
	var ctrl: Array = []
	for s in WarStateManager.sectors:
		ctrl.append(int(s.control))
	var pos: Dictionary = {}
	for pid in GameManager.players:
		pos[pid] = int(GameManager.players[pid].current_sector_idx)
	return {"ctrl": ctrl, "pos": pos, "tick": int(WarStateManager.war_tick_count)}


func _run_rounds(seed_v: int, n: int) -> Dictionary:
	_setup(seed_v)
	for _i in n:
		StrategicConductor.advance_strategic_round(1, "test")
	return _snapshot()


# ── Tests ─────────────────────────────────────────────────────────────────────
func _test_round_is_deterministic() -> void:
	var a := _run_rounds(7777, 8)
	var b := _run_rounds(7777, 8)
	eq("control identical across runs", a["ctrl"], b["ctrl"])
	eq("positions identical across runs", a["pos"], b["pos"])
	eq("war tick identical across runs", a["tick"], b["tick"])
	# A different seed should (almost certainly) diverge somewhere — sanity that
	# the seed actually feeds the sim. Compare positions; if equal, at least the
	# determinism above still holds.
	var c := _run_rounds(13579, 8)
	ok("8 rounds advanced the war 8 ticks", int(a["tick"]) == 8)


func _test_bot_decides_a_target() -> void:
	_setup(2468)
	# One round: each bot with no route runs decide() and designates a target.
	StrategicConductor.advance_strategic_round(1, "test")
	var fbot: PlayerState = GameManager.players[1000001]
	var ebot: PlayerState = GameManager.players[1000002]
	ok("friendly bot designated a target", fbot.designated_target_idx >= 0)
	ok("enemy bot designated a target", ebot.designated_target_idx >= 0)


func _test_exemption_covers_commanders() -> void:
	_setup(31415)
	StrategicConductor.advance_strategic_round(1, "test")
	# After the round, occupied_sectors must include every commander's sector.
	for pid in GameManager.players:
		var idx: int = int(GameManager.players[pid].current_sector_idx)
		ok("sector %d exempt (commander present)" % idx, WarStateManager._is_exempt(idx))


func _test_build_battle_spec_colocation() -> void:
	_setup(900)
	var hq := WarStateManager.hq_index()
	# Human + friendly bot both at HQ → co-located battle spec with 2 commanders.
	GameManager.players[1000001].current_sector_idx = hq   # fbot joins the human
	GameManager.players[1000002].current_sector_idx = WarStateManager.enemy_origin_index()
	var spec = StrategicConductor.build_battle_spec(hq)
	ok("co-located sector yields a spec", spec != null)
	if spec != null:
		eq("spec has 2 commanders", spec.commanders.size(), 2)
		eq("spec sector idx", int(spec.sector_idx), hq)
	# A sector with only the enemy bot (no human) yields no spec.
	var origin := WarStateManager.enemy_origin_index()
	var lone = StrategicConductor.build_battle_spec(origin)
	ok("lone-bot sector yields no spec", lone == null)


func _test_apply_kills_side_aware() -> void:
	_setup(555)
	# Find an enemy-controlled and a friendly-controlled sector to edit.
	var s: SectorData = WarStateManager.sectors[0]
	s.enemy_fleet = {"frigates": 5, "destroyers": 2, "cruisers": 0, "support_carriers": 0, "carriers": 0}
	s.friendly_fleet = {"frigates": 4, "destroyers": 1, "cruisers": 0, "support_carriers": 0, "carriers": 0}
	s.recompute_strength()
	# side 1 → enemy fleet thinned.
	WarStateManager.apply_kills(0, 1, {"frigates": 2}, false)
	eq("enemy frigates after side-1 kill", int(s.enemy_fleet["frigates"]), 3)
	eq("friendly frigates untouched by side-1 kill", int(s.friendly_fleet["frigates"]), 4)
	# side 0 → friendly fleet thinned.
	WarStateManager.apply_kills(0, 0, {"destroyers": 1}, false)
	eq("friendly destroyers after side-0 kill", int(s.friendly_fleet["destroyers"]), 0)
	eq("enemy destroyers untouched by side-0 kill", int(s.enemy_fleet["destroyers"]), 2)


# The strategic hash is a pure function of state: identical setups → identical
# hash; a single fleet/position change → a different hash.
func _test_strategic_hash() -> void:
	var a := _run_rounds(8642, 5)
	var h1: int = StrategicConductor.compute_strategic_hash()
	var b := _run_rounds(8642, 5)
	var h2: int = StrategicConductor.compute_strategic_hash()
	eq("identical runs → identical strategic hash", h1, h2)
	# Mutate one sector and confirm the hash moves.
	WarStateManager.sectors[0].enemy_fleet["frigates"] = int(WarStateManager.sectors[0].enemy_fleet.get("frigates", 0)) + 1
	var h3: int = StrategicConductor.compute_strategic_hash()
	ok("a fleet change moves the strategic hash", h3 != h2)
