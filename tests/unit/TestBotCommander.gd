extends "res://tests/TestBase.gd"

# Deterministic mission-pick + travel guardrail for the strategic bot commander.
# BotCommander reads/writes a PlayerState-shaped object; we inject a stub that
# declares the M0 commander fields so the module works regardless of whether the
# real PlayerState extension has landed.

const BotCommanderScript = preload("res://scripts/net/BotCommander.gd")
const MissionGeneratorScript = preload("res://scripts/autoloads/MissionGenerator.gd")
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const Factions = preload("res://scripts/data/Factions.gd")
const SGraph = preload("res://scripts/data/SectorGraph.gd")


func _init() -> void:
	super("BotCommander")


func run() -> void:
	_test_picks_and_routes_deterministically()
	_test_travel_one_hop_per_call()
	_test_replan_when_route_broken()
	_test_no_replan_while_route_live()
	_test_shop_buys_own_faction_hulls()
	_test_shop_respects_budget_and_capacity()
	_test_shop_class_gate()
	_test_shop_deterministic()
	_test_routing_sentinel_direction()


# Stub commander matching the M0 PlayerState shape BotCommander touches.
class StubCommander extends RefCounted:
	var side: int = SectorData.SectorControl.FRIENDLY
	var commander_id: int = 0
	var current_sector_idx: int = 0
	var designated_target_idx: int = -1
	var designated_mission_type: int = 0
	var ai_scratch: Dictionary = {}
	var carrier_class: int = 0
	var carrier_hull_pct: float = 1.0
	var wings: Array = []


# Linear chain: F(0,HQ) — E(1) — E(2,carrier). The bot should pick a mission
# and (with a CARRIER_STRIKE one hop out) target sector 1.
func _build_chain() -> void:
	var f := SectorData.new()
	f.control = SectorData.SectorControl.FRIENDLY
	f.is_hq = true
	f.strategic_value = 3
	var e1 := SectorData.new()
	e1.control = SectorData.SectorControl.ENEMY
	e1.strategic_value = 3
	e1.enemy_fleet = {"frigates": 2, "destroyers": 0, "cruisers": 0, "support_carriers": 0, "carriers": 1}
	var e2 := SectorData.new()
	e2.control = SectorData.SectorControl.ENEMY
	e2.strategic_value = 4
	e2.enemy_fleet = {"frigates": 3, "destroyers": 0, "cruisers": 0, "support_carriers": 0, "carriers": 1}
	f.adjacent_indices  = [1]
	e1.adjacent_indices = [0, 2]
	e2.adjacent_indices = [1]
	for s in [f, e1, e2]:
		s.recompute_strength()
	WarStateManager.sectors = [f, e1, e2]
	WarStateManager.campaign_seed = 4242
	WarStateManager.war_tick_count = 0


func _gen() -> Node:
	return MissionGeneratorScript.new()


func _test_picks_and_routes_deterministically() -> void:
	_build_chain()
	var bot := BotCommanderScript.new()
	var gen := _gen()

	var ps1 := StubCommander.new()
	ps1.current_sector_idx = 0
	bot.decide(ps1, gen, 0, 4242)

	var ps2 := StubCommander.new()
	ps2.current_sector_idx = 0
	bot.decide(ps2, gen, 0, 4242)

	# Same synchronized inputs → identical designation + route.
	eq("deterministic target", ps1.designated_target_idx, ps2.designated_target_idx)
	eq("deterministic mtype", ps1.designated_mission_type, ps2.designated_mission_type)
	eq("deterministic route", str(ps1.ai_scratch.get("route", [])), str(ps2.ai_scratch.get("route", [])))
	ok("a target was chosen", ps1.designated_target_idx >= 0)
	ok("a route was planned", (ps1.ai_scratch.get("route", []) as Array).size() >= 1)

	# CARRIER_STRIKE on the adjacent enemy carrier (idx 1) is the top priority —
	# it should win the score and produce a single-hop route [1].
	eq("targets adjacent carrier sector", ps1.designated_target_idx, 1)
	eq("route is single hop to 1", str(ps1.ai_scratch.get("route", [])), str([1]))
	gen.free()


func _test_travel_one_hop_per_call() -> void:
	_build_chain()
	var bot := BotCommanderScript.new()
	var gen := _gen()
	var ps := StubCommander.new()
	ps.current_sector_idx = 0
	# Force a two-hop target (the deep carrier sector 2) by designating directly
	# through a planned route so we can watch the per-call advance.
	ps.ai_scratch = {"target": 2, "mtype": 0, "route": [1, 2]}

	var a := bot.advance_travel(ps)
	eq("first hop lands on 1", a, 1)
	eq("current updated to 1", ps.current_sector_idx, 1)
	eq("route shrinks to [2]", str(ps.ai_scratch.get("route", [])), str([2]))

	var b := bot.advance_travel(ps)
	eq("second hop lands on 2", b, 2)
	eq("current updated to 2", ps.current_sector_idx, 2)
	ok("route exhausted", (ps.ai_scratch.get("route", []) as Array).is_empty())
	ok("arrived at target", bot.at_target(ps))
	gen.free()


func _test_replan_when_route_broken() -> void:
	_build_chain()
	var bot := BotCommanderScript.new()
	var gen := _gen()
	var ps := StubCommander.new()
	# Current is 0, but the route's next hop (2) is NOT adjacent to 0 — the bot
	# must re-plan toward the target (2) and step onto the real next hop (1).
	ps.current_sector_idx = 0
	ps.ai_scratch = {"target": 2, "mtype": 0, "route": [2]}
	var a := bot.advance_travel(ps)
	eq("re-planned hop lands on 1", a, 1)
	eq("current updated to 1", ps.current_sector_idx, 1)
	gen.free()


func _test_no_replan_while_route_live() -> void:
	_build_chain()
	var bot := BotCommanderScript.new()
	var gen := _gen()
	var ps := StubCommander.new()
	ps.current_sector_idx = 0
	ps.ai_scratch = {"target": 1, "mtype": 0, "route": [1]}
	ps.designated_target_idx = 1
	# decide() must be a no-op while a route is in flight (no re-plan churn).
	bot.decide(ps, gen, 5, 4242)
	eq("route unchanged while live", str(ps.ai_scratch.get("route", [])), str([1]))
	eq("target unchanged while live", ps.designated_target_idx, 1)
	gen.free()


# ── Bot purchases (specs/factions.md F4) ──────────────────────────────────────

# A real PlayerState: buy_wing touches the full roster shape (deploy / reserve
# sets, bay indices, pilots), so a stub would only mirror it.
func _shopper(faction: int, budget: int, cls: int) -> PlayerState:
	var ps := PlayerState.new()
	ps.faction = faction
	ps.commander_id = 1_000_001 + faction
	ps.carrier_class = cls
	ps.score = budget
	ps.wings = []
	ps.deployed_wing_indices = []
	ps.reserve_wing_indices = []
	return ps


func _test_shop_buys_own_faction_hulls() -> void:
	var bot := BotCommanderScript.new()
	for fac in Factions.COUNT:
		var tag := Factions.tag(fac)
		var ps := _shopper(fac, 5000, 2)
		var bought: Array = bot.shop(ps, SimRandom.mix([77, fac]))
		var allowed: Array = CampaignCmds.shop_wing_types(fac)
		ok("%s bot bought something" % tag, bought.size() > 0)
		var all_allowed := true
		var all_stamped := true
		var has_capital := false
		var has_small := false
		for w: WingData in ps.wings:
			all_allowed = all_allowed and allowed.has(int(w.wing_type))
			all_stamped = all_stamped and w.faction == fac
			has_capital = has_capital or w.is_capital()
			has_small = has_small or not w.is_capital()
		ok("%s bot never buys a role its faction lacks" % tag, all_allowed)
		ok("%s bought wings carry the faction" % tag, all_stamped)
		ok("%s bot fields both capitals and small craft" % tag, has_capital and has_small)
		eq("%s every bought wing is deployed" % tag,
			(ps.deployed_wing_indices as Array).size() + (ps.reserve_wing_indices as Array).size(),
			ps.wings.size())
	# The gaps by name: no Lyceum bomber, no Cave Cat / Litany gunship or recon.
	for pair in [[Factions.Id.LYCEUM, WingData.WingType.BOMBER],
			[Factions.Id.CAVE_CATS, WingData.WingType.GUNSHIP],
			[Factions.Id.CAVE_CATS, WingData.WingType.RECON],
			[Factions.Id.LITANY, WingData.WingType.GUNSHIP],
			[Factions.Id.LITANY, WingData.WingType.RECON]]:
		var ps := _shopper(int(pair[0]), 20000, 2)
		bot.shop(ps, 5)
		var found := false
		for w: WingData in ps.wings:
			found = found or int(w.wing_type) == int(pair[1])
		ok("%s never buys %s" % [Factions.tag(int(pair[0])),
			WingData.WingType.keys()[int(pair[1])]], not found)


func _test_shop_respects_budget_and_capacity() -> void:
	var bot := BotCommanderScript.new()
	for fac in Factions.COUNT:
		var tag := Factions.tag(fac)
		for budget in [0, 240, 1300, 5000, 60000]:
			var ps := _shopper(fac, budget, 2)
			# One visit caps its purchases; repeat visits until it stops.
			for visit in 4:
				if bot.shop(ps, 11 + visit).is_empty():
					break
			var spent := 0
			for w: WingData in ps.wings:
				spent += CampaignCmds.wing_cost(fac, int(w.wing_type))
			ok("%s %d: spent within budget" % [tag, budget], spent <= budget)
			eq("%s %d: score drops by the spend" % [tag, budget], ps.score, budget - spent)
			ok("%s %d: bays not overfilled" % [tag, budget],
				CampaignCmds.bays_used(ps) <= CampaignCmds.bay_count(ps))
			ok("%s %d: escorts not overfilled" % [tag, budget],
				CampaignCmds.escorts_used(ps) <= CampaignCmds.escort_count(ps))
			# Done shopping means nothing else is both affordable and fits.
			eq("%s %d: nothing left to buy" % [tag, budget], bot.next_purchase(ps), -1)
	var broke := _shopper(Factions.Id.FEDERATION, 0, 2)
	eq("no score buys nothing", bot.shop(broke, 1).size(), 0)


func _test_shop_class_gate() -> void:
	var bot := BotCommanderScript.new()
	for fac in Factions.COUNT:
		var ps := _shopper(fac, 20000, 0)   # Escort carrier: no cruiser yet
		bot.shop(ps, 3)
		var cruiser := false
		for w: WingData in ps.wings:
			cruiser = cruiser or int(w.wing_type) == WingData.WingType.CRUISER
		ok("%s escort carrier never buys a cruiser" % Factions.tag(fac), not cruiser)


func _test_shop_deterministic() -> void:
	var bot := BotCommanderScript.new()
	for fac in Factions.COUNT:
		var a := _shopper(fac, 5000, 1)
		var b := _shopper(fac, 5000, 1)
		var ta: Array = bot.shop(a, 4242)
		var tb: Array = bot.shop(b, 4242)
		eq("%s same state buys the same wings" % Factions.tag(fac), str(ta), str(tb))
		var pa: Array = []
		var pb: Array = []
		for w: WingData in a.wings: pa.append(w.pilot.callsign if w.pilot else "")
		for w: WingData in b.wings: pb.append(w.pilot.callsign if w.pilot else "")
		eq("%s same pilots" % Factions.tag(fac), str(pa), str(pb))


# Routing now runs on the shared SectorGraph BFS. The sentinel direction is
# SIM-VISIBLE: _score subtracts hops * W_DIST, so an unreachable target must
# come back LARGE (sinks the candidate) and never -1 (which would ADD 12 points
# and make unreachable targets the bot's first pick).
func _test_routing_sentinel_direction() -> void:
	var bot := BotCommanderScript.new()
	# 0 — 1 — 2,  and an ISLAND(3) with no edges.
	var sectors: Array = []
	for _i in 4:
		var s := SectorData.new()
		s.control = SectorData.SectorControl.ENEMY
		sectors.append(s)
	(sectors[0] as SectorData).adjacent_indices = [1]
	(sectors[1] as SectorData).adjacent_indices = [0, 2]
	(sectors[2] as SectorData).adjacent_indices = [1]
	(sectors[3] as SectorData).adjacent_indices = []

	eq("hops to self", bot._hops_to(sectors, 0, 0), 0)
	eq("hops one away", bot._hops_to(sectors, 0, 1), 1)
	eq("hops two away", bot._hops_to(sectors, 0, 2), 2)
	eq("island is UNREACHABLE", bot._hops_to(sectors, 0, 3), SGraph.UNREACHABLE)
	eq("out of range is UNREACHABLE", bot._hops_to(sectors, 0, 99), SGraph.UNREACHABLE)
	ok("UNREACHABLE is large and positive, so it sorts last",
		SGraph.UNREACHABLE > 0 and SGraph.UNREACHABLE > sectors.size())

	# A precomputed prev map (decide() shares one across every candidate) must
	# answer identically to the on-demand path.
	var prev: Dictionary = SGraph.prev_map(sectors, 0)
	eq("shared prev map matches", bot._hops_to(sectors, 0, 2, prev), bot._hops_to(sectors, 0, 2))

	# Reachable-vs-unreachable must order the way the score expects.
	var reach := bot._score(_mission(MissionData.MissionType.RECON, 1), bot._hops_to(sectors, 0, 2))
	var island := bot._score(_mission(MissionData.MissionType.RECON, 1), bot._hops_to(sectors, 0, 3))
	ok("an unreachable candidate scores below a reachable one", island < reach)

	# Routes: excludes the source, ends at the target, empty when unreachable.
	eq("route 0->2", str(bot._plan_route(sectors, 0, 2)), str([1, 2]))
	eq("route to self is empty", str(bot._plan_route(sectors, 0, 0)), str([]))
	eq("route to island is empty", str(bot._plan_route(sectors, 0, 3)), str([]))
	eq("route out of range is empty", str(bot._plan_route(sectors, 0, 99)), str([]))


func _mission(mtype: int, difficulty: int) -> MissionData:
	var m := MissionData.new()
	m.mission_type = mtype
	m.difficulty = difficulty
	return m
