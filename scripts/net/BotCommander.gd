class_name BotCommander
extends RefCounted

# ── Strategic bot commander — deterministic mission pick + travel (M4) ────────
#
# A bot commander acts once per strategic round: if it has no live route, it
# generates mission candidates for its side, scores them, designates the best,
# and stores a BFS route to the target in ps.ai_scratch. On each subsequent
# round it advances one sector along that route; on arrival the (M3) integrator
# resolves the mission via AbstractCommand/AbstractCombat.
#
# This module is PURE w.r.t. lockstep: every decision is a function of
# synchronized state. The scoring tiebreak and any choice between equal-score
# candidates route through SimRandom keyed on
# (match_seed, war_tick_count, commander_id, candidate_idx). NEVER bare randf().
#
# State lives in the commander's PlayerState (extended in M0):
#   ps.side                 — SectorData.SectorControl (FRIENDLY / ENEMY)
#   ps.commander_id         — stable id, identical on all clients
#   ps.current_sector_idx   — where the carrier is
#   ps.designated_target_idx / ps.designated_mission_type — the active objective
#   ps.ai_scratch: Dictionary — bot-private scratch ("route", "target", "mtype")
#
# The fields are read defensively via _psget so this module loads even before
# the M0 PlayerState extension lands; tests inject a stub PlayerState exposing
# the same shape.

# Scoring weights. Priority dominates (a CARRIER_STRIKE is always worth chasing
# over a distant RECON), distance is a mild discount, and the threat ratio gives
# a small nudge toward the more decisive matchup.
const W_PRI  := 100.0    # per priority rank (higher rank = more attractive)
const W_DIST := 12.0     # per hop to the target
const W_THREAT := 8.0    # × clamped threat-ratio term

# Priority rank by mission type — higher = more urgent. Mirrors the builder
# pass order in MissionGenerator (top of the list = highest rank). A type not
# listed scores rank 0.
const _PRIORITY_RANK := {
	MissionData.MissionType.CARRIER_STRIKE:  11,
	MissionData.MissionType.DEFEND:          10,   # critical-defend / defend share the type
	MissionData.MissionType.RELIEVE:          9,
	MissionData.MissionType.BATTLE:           8,
	MissionData.MissionType.STRIKE:           7,
	MissionData.MissionType.SWEEP:            6,
	MissionData.MissionType.LOGISTIC_STRIKE:  5,
	MissionData.MissionType.ESCORT_RESUPPLY:  4,
	MissionData.MissionType.INTERCEPT:        3,
	MissionData.MissionType.RECON:            1,
}

const _CANDIDATE_COUNT := 5

const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const Factions = preload("res://scripts/data/Factions.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")

# ── Purchases (specs/factions.md F4) ─────────────────────────────────────────
# What a bot wants in its hangar, per faction: wing type → desire weight. A
# purchase picks the type with the highest weight / (1 + wings of that type it
# already has), among the types its faction's shop offers that it can afford
# and fit. So the first buys follow the weights and later ones spread out. A
# type missing here (or weighted 0) is never bought; a role the faction lacks is
# never offered by the shop in the first place.
#
# Federation: combined arms, missiles and torpedoes. Cave Cats: pounce strikers
# and claws, brawler capitals, few scouts. Lyceum: beam strikers, the Mirror
# screen and long-beam capitals (no bomber to buy). Litany: cheap shielded
# Acolytes and torpedo Censers around a heavy capital for zeal.
const BUY_WEIGHTS: Dictionary = {
	Factions.Id.FEDERATION: {
		WingData.WingType.FIGHTER: 1.0, WingData.WingType.BOMBER: 0.9,
		WingData.WingType.HEAVY_FIGHTER: 0.8, WingData.WingType.GUNSHIP: 0.5,
		WingData.WingType.SCOUT: 0.25, WingData.WingType.RECON: 0.3,
		WingData.WingType.FRIGATE: 0.6, WingData.WingType.DESTROYER: 0.8,
		WingData.WingType.CRUISER: 0.9,
	},
	Factions.Id.CAVE_CATS: {
		WingData.WingType.HEAVY_FIGHTER: 1.0, WingData.WingType.FIGHTER: 1.0,
		WingData.WingType.BOMBER: 0.7, WingData.WingType.SCOUT: 0.35,
		WingData.WingType.FRIGATE: 0.7, WingData.WingType.DESTROYER: 0.8,
		WingData.WingType.CRUISER: 0.6,
	},
	Factions.Id.LYCEUM: {
		WingData.WingType.HEAVY_FIGHTER: 1.0, WingData.WingType.FIGHTER: 0.9,
		WingData.WingType.GUNSHIP: 0.8, WingData.WingType.RECON: 0.5,
		WingData.WingType.SCOUT: 0.25, WingData.WingType.FRIGATE: 0.6,
		WingData.WingType.DESTROYER: 0.9, WingData.WingType.CRUISER: 1.0,
	},
	Factions.Id.LITANY: {
		WingData.WingType.FIGHTER: 1.0, WingData.WingType.BOMBER: 0.9,
		WingData.WingType.HEAVY_FIGHTER: 0.8, WingData.WingType.SCOUT: 0.2,
		WingData.WingType.FRIGATE: 0.6, WingData.WingType.DESTROYER: 0.9,
		WingData.WingType.CRUISER: 1.0,
	},
}
const _SALT_BOT_BUY := 0xB07_B0B
# Safety cap on wings bought in one shopping call (the budget and the hangar
# end it long before this).
const _MAX_BUYS_PER_VISIT := 16


# ── Public API ────────────────────────────────────────────────────────────────

# Decide an objective if the bot has none live. Generates candidates for the
# bot's side, scores them, designates the winner, and plans a route. No-op when
# a route is already in flight. `gen` is the MissionGenerator (defaults to the
# autoload); injectable for tests. `war_tick`, `match_seed` are synchronized
# state used for the SimRandom tiebreak (default to the live managers).
func decide(ps, gen = null, war_tick: int = -1, match_seed: int = -1) -> void:
	if ps == null:
		return
	var scratch: Dictionary = _scratch(ps)
	# Already committed to a route — keep advancing it, don't re-plan.
	var route: Array = scratch.get("route", [])
	if route is Array and route.size() > 0:
		return

	var generator = gen if gen != null else MissionGenerator
	var seed_v := match_seed if match_seed >= 0 else _match_seed()
	var tick := war_tick if war_tick >= 0 else int(WarStateManager.war_tick_count)

	# ps.side is the team-aligned side (0 friendly / 1 enemy); convert to the
	# SectorControl perspective the generator expects (ENEMY == 2, not 1).
	var side: int = int(_psget(ps, "side", 0))
	var sectors: Array = WarStateManager.sectors
	var ctx = generator.context_for_side01(side, sectors)

	var candidates: Array = generator.generate_mission_set_for(ctx, _CANDIDATE_COUNT)
	if candidates.is_empty():
		return

	var from_idx: int = int(_psget(ps, "current_sector_idx", ctx.origin_idx))
	var cmd_id: int = int(_psget(ps, "commander_id", 0))

	# One BFS from the bot's sector serves every candidate's hop count and the
	# chosen route (it was recomputed per call before; same graph, same result).
	var prev: Dictionary = {}
	if from_idx >= 0 and from_idx < sectors.size():
		prev = _bfs_prev(sectors, from_idx)

	var best_i := -1
	var best_score := -INF
	for i in candidates.size():
		var m: MissionData = candidates[i]
		var hops := _hops_to(sectors, from_idx, m.target_sector_idx, prev)
		var score := _score(m, hops)
		# Deterministic tiebreak: keyed jitter strictly inside one W_DIST step so
		# it never overrides a genuine score gap, only breaks exact ties.
		var jitter := SimRandom.randf_mix([seed_v, tick, cmd_id, i]) * (W_DIST * 0.5)
		score += jitter
		if score > best_score:
			best_score = score
			best_i = i

	if best_i < 0:
		return

	var chosen: MissionData = candidates[best_i]
	var plan := _plan_route(sectors, from_idx, chosen.target_sector_idx, prev)

	scratch["target"] = chosen.target_sector_idx
	scratch["mtype"]  = int(chosen.mission_type)
	scratch["route"]  = plan
	_set_scratch(ps, scratch)

	# Mirror the designation onto the commander's persisted scalars (the same
	# fields a human's designate_mission writes), so the war map + integrator
	# read a uniform "this commander is going here" signal.
	_psset(ps, "designated_target_idx", chosen.target_sector_idx)
	_psset(ps, "designated_mission_type", int(chosen.mission_type))


# Advance one sector along the stored route. Pops the next hop, sets
# ps.current_sector_idx, and re-plans if the target became invalid (e.g. the
# sector flipped out from under the route). One sector per call. Returns the
# new current sector index (or the unchanged one if there's nothing to do).
func advance_travel(ps) -> int:
	if ps == null:
		return -1
	var scratch: Dictionary = _scratch(ps)
	var route: Array = scratch.get("route", [])
	var cur: int = int(_psget(ps, "current_sector_idx", -1))
	if not (route is Array) or route.is_empty():
		return cur

	var sectors: Array = WarStateManager.sectors
	var target: int = int(scratch.get("target", -1))

	# Re-plan if the route's next hop is no longer adjacent to where we are, or
	# the target slid out of range — the strategic map shifts between rounds.
	var next_hop: int = int(route[0])
	if not _is_adjacent(sectors, cur, next_hop):
		var replan := _plan_route(sectors, cur, target)
		if replan.is_empty():
			# Target unreachable / already there — clear the route so decide()
			# re-plans next round.
			scratch["route"] = []
			_set_scratch(ps, scratch)
			return cur
		route = replan
		next_hop = int(route[0])

	# Pop the hop and move.
	route.remove_at(0)
	scratch["route"] = route
	_set_scratch(ps, scratch)
	_psset(ps, "current_sector_idx", next_hop)
	return next_hop


# True when the bot has arrived at its designated target (route exhausted).
func at_target(ps) -> bool:
	if ps == null:
		return false
	var scratch: Dictionary = _scratch(ps)
	var route: Array = scratch.get("route", [])
	var cur: int = int(_psget(ps, "current_sector_idx", -1))
	var target: int = int(scratch.get("target", -1))
	return target >= 0 and cur == target and (not (route is Array) or route.is_empty())


# Clear the bot's plan — call after the mission at the target resolves so
# decide() picks a fresh objective next round.
func clear_plan(ps) -> void:
	if ps == null:
		return
	var scratch: Dictionary = _scratch(ps)
	scratch["route"] = []
	scratch["target"] = -1
	scratch["mtype"] = 0
	_set_scratch(ps, scratch)
	_psset(ps, "designated_target_idx", -1)
	_psset(ps, "designated_mission_type", 0)


# ── Purchases ─────────────────────────────────────────────────────────────────

# The wing type commander `ps` would buy next with its score, or -1 when nothing
# it wants is affordable and fits. Pure: reads only the commander's synchronized
# state (faction, score, carrier class, roster, deploy/reserve sets).
func next_purchase(ps) -> int:
	var fac: int = int(_psget(ps, "faction", 0))
	var weights: Dictionary = BUY_WEIGHTS.get(fac, BUY_WEIGHTS[Factions.Id.FEDERATION])
	var score: int = int(_psget(ps, "score", 0))
	var owned: Dictionary = {}
	for w in _psget(ps, "wings", []):
		if w != null and w.is_operational():
			owned[int(w.wing_type)] = int(owned.get(int(w.wing_type), 0)) + 1
	var best := -1
	var best_v := 0.0
	# shop_wing_types is in WING_COSTS order, so equal values keep the first.
	for wtype: int in CampaignCmds.shop_wing_types(fac):
		var want: float = float(weights.get(wtype, 0.0))
		if want <= 0.0:
			continue
		var cost: int = CampaignCmds.wing_cost(fac, wtype)
		if cost < 0 or cost > score:
			continue
		if not _can_field(ps, wtype):
			continue
		var v: float = want / (1.0 + float(owned.get(wtype, 0)))
		if v > best_v:
			best_v = v
			best = wtype
	return best


# Spend the commander's score on wings of its own faction, one purchase at a
# time through CampaignCommands.buy_wing (the same gate as the human shop).
# `key` is a SimRandom mix of synchronized state; each purchase's pilot roll
# folds in the roster size. Returns the wing types bought, in order.
func shop(ps, key: int) -> Array:
	var bought: Array = []
	if ps == null:
		return bought
	for _i in _MAX_BUYS_PER_VISIT:
		var wtype := next_purchase(ps)
		if wtype < 0:
			break
		var pilot_key: int = SimRand.mix([_SALT_BOT_BUY, key, (ps.wings as Array).size()])
		if not CampaignCmds.buy_wing(ps, wtype, pilot_key):
			break
		bought.append(wtype)
	return bought


# Would a `wtype` wing fit the commander's carrier right now (class gate, free
# bays / escort slots)? Mirrors the checks in CampaignCommands.buy_wing.
func _can_field(ps, wtype: int) -> bool:
	if int(_psget(ps, "carrier_class", 0)) < int(CampaignCmds.WING_MIN_CLASS.get(wtype, 0)):
		return false
	if WingData.ESCORT_SLOTS.has(wtype):
		return CampaignCmds.escort_count(ps) - CampaignCmds.escorts_used(ps) \
			>= int(WingData.ESCORT_SLOTS[wtype])
	return CampaignCmds.bay_count(ps) - CampaignCmds.bays_used(ps) \
		>= int(WingData.BAY_SLOTS.get(wtype, 1))


# ── Scoring ───────────────────────────────────────────────────────────────────

func _score(m: MissionData, hops: int) -> float:
	var rank: int = int(_PRIORITY_RANK.get(m.mission_type, 0))
	var pri := float(rank) * W_PRI
	var dist := float(hops) * W_DIST
	# Threat term: a higher-difficulty mission near our strength is more
	# decisive to commit to. difficulty is 1..5; normalise to 0..1.
	var threat := clampf(float(m.difficulty) / 5.0, 0.0, 1.0) * W_THREAT
	return pri - dist + threat


# ── Routing (BFS over adjacency) ────────────────────────────────────────────────

# Hop count from `from_idx` to `to_idx` over the adjacency graph. Returns a
# large number when unreachable so it sorts last.
# `prev` is an optional precomputed _bfs_prev(sectors, from_idx); empty = compute.
func _hops_to(sectors: Array, from_idx: int, to_idx: int, prev: Dictionary = {}) -> int:
	if from_idx == to_idx:
		return 0
	if from_idx < 0 or from_idx >= sectors.size() or to_idx < 0 or to_idx >= sectors.size():
		return 9999
	if prev.is_empty():
		prev = _bfs_prev(sectors, from_idx)
	if int(prev.get(to_idx, -1)) == -1 and to_idx != from_idx:
		return 9999
	# Walk back from target to source counting hops.
	var n := 0
	var cur := to_idx
	while cur != from_idx:
		var p: int = int(prev.get(cur, -1))
		if p == -1:
			return 9999
		cur = p
		n += 1
	return n


# Shortest path from `from_idx` to `to_idx` as an ordered list of sector indices
# (excluding `from_idx`, ending at `to_idx`). Empty when already there or
# unreachable.
func _plan_route(sectors: Array, from_idx: int, to_idx: int, prev: Dictionary = {}) -> Array:
	var out: Array = []
	if from_idx == to_idx or from_idx < 0 or to_idx < 0:
		return out
	if from_idx >= sectors.size() or to_idx >= sectors.size():
		return out
	if prev.is_empty():
		prev = _bfs_prev(sectors, from_idx)
	if int(prev.get(to_idx, -1)) == -1:
		return out
	# Reconstruct path target → source, then reverse.
	var rev: Array = []
	var cur := to_idx
	while cur != from_idx:
		rev.append(cur)
		var p: int = int(prev.get(cur, -1))
		if p == -1:
			return []   # broken chain — unreachable
		cur = p
	rev.reverse()
	return rev


# BFS predecessor map from `src`. prev[i] = the node we reached i from
# (prev[src] = src). Deterministic: neighbours are visited in adjacency-list
# order, which is itself derived from the seeded sector map.
func _bfs_prev(sectors: Array, src: int) -> Dictionary:
	var prev: Dictionary = {src: src}
	var queue: Array[int] = [src]
	while queue.size() > 0:
		var cur: int = queue.pop_front()
		for nb in sectors[cur].adjacent_indices:
			if not prev.has(nb):
				prev[nb] = cur
				queue.append(nb)
	return prev


func _is_adjacent(sectors: Array, a: int, b: int) -> bool:
	if a < 0 or a >= sectors.size():
		return false
	return b in sectors[a].adjacent_indices


# ── PlayerState field access (defensive) ──────────────────────────────────────
# Read/write commander fields. Uses Object.get/set so this module loads even if
# the M0 PlayerState extension isn't present yet; a missing field reads as the
# supplied default.

func _scratch(ps) -> Dictionary:
	var sc = _psget(ps, "ai_scratch", null)
	if sc is Dictionary:
		return sc
	return {}


func _set_scratch(ps, scratch: Dictionary) -> void:
	_psset(ps, "ai_scratch", scratch)


func _psget(ps, field: String, default_v: Variant) -> Variant:
	var v = ps.get(field)
	if v == null:
		return default_v
	return v


func _psset(ps, field: String, value: Variant) -> void:
	# Only set if the property exists, so we don't silently create a dynamic
	# property on a RefCounted that doesn't declare it.
	if field in ps:
		ps.set(field, value)


func _match_seed() -> int:
	# NetManager (autoload) carries the synchronized match seed; in an SP match
	# with no active net session it is 0, so fall back to the campaign seed
	# (also part of the synchronized lobby handshake). Callers in tests pass an
	# explicit seed and never reach this.
	var ms: int = int(NetManager.match_seed)
	if ms != 0:
		return ms
	return int(WarStateManager.campaign_seed)
