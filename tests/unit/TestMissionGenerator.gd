extends "res://tests/TestBase.gd"


const MissionGenScript = preload("res://scripts/autoloads/MissionGenerator.gd")
const SGraph = preload("res://scripts/data/SectorGraph.gd")


func _init() -> void:
	super("MissionGenerator")


func run() -> void:
	_test_find_hq()
	_test_ratio_to_difficulty()
	_test_bfs_from_friendly()
	_test_border_only_strike()
	_test_border_only_sweep()
	_test_border_only_recon()
	_test_enemy_side_strike()
	_test_anchor_for_side()
	_test_dispatch_gate_varies()
	_test_build_recon_uses_foe_fleet()
	_test_strike_posture_per_campaign()
	_test_sector_graph_dist_array()
	_test_unreachable_sorts_last()


func _make_gen() -> Node:
	return load("res://scripts/autoloads/MissionGenerator.gd").new()


# A FRIENDLY-side context anchored at HQ (the human path's perspective). The
# builders take (sectors, origin_idx, ctx); pre-refactor tests passed only the
# first two, so wrap them with this.
func _friendly_ctx(gen: Node, sectors: Array):
	return gen.make_context(SectorData.SectorControl.FRIENDLY, sectors)


func _enemy_ctx(gen: Node, sectors: Array):
	return gen.make_context(SectorData.SectorControl.ENEMY, sectors)


func _make_sector(control: int, is_hq: bool = false,
		enemy_fleet: Dictionary = {}) -> SectorData:
	var s := SectorData.new()
	s.control    = control
	s.is_hq      = is_hq
	s.enemy_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 0, "carriers": 0}
	for k in enemy_fleet:
		s.enemy_fleet[k] = enemy_fleet[k]
	s.strategic_value = 2
	s.recompute_strength()
	return s


func _test_find_hq() -> void:
	var gen: Node = _make_gen()
	var sectors: Array = [
		_make_sector(SectorData.SectorControl.FRIENDLY),
		_make_sector(SectorData.SectorControl.FRIENDLY, true),
		_make_sector(SectorData.SectorControl.ENEMY),
	]
	eq("find_hq returns index 1", gen._find_hq(sectors), 1)

	var no_hq: Array = [
		_make_sector(SectorData.SectorControl.FRIENDLY),
		_make_sector(SectorData.SectorControl.ENEMY),
	]
	eq("find_hq returns -1 when no HQ", gen._find_hq(no_hq), -1)
	gen.free()


func _test_ratio_to_difficulty() -> void:
	var gen: Node = _make_gen()
	eq("ratio 0.5 = difficulty 1", gen._ratio_to_difficulty(0.5), 1)
	eq("ratio 1.0 = difficulty 2", gen._ratio_to_difficulty(1.0), 2)
	eq("ratio 1.5 = difficulty 3", gen._ratio_to_difficulty(1.5), 3)
	eq("ratio 2.0 = difficulty 4", gen._ratio_to_difficulty(2.0), 4)
	eq("ratio 3.0 = difficulty 5", gen._ratio_to_difficulty(3.0), 5)
	gen.free()


func _test_bfs_from_friendly() -> void:
	var gen: Node = _make_gen()
	# Linear chain: F(0) — C(1) — E(2) — E(3)
	var sectors: Array = []
	for _i in 4:
		sectors.append(_make_sector(SectorData.SectorControl.ENEMY))
	(sectors[0] as SectorData).control = SectorData.SectorControl.FRIENDLY
	(sectors[1] as SectorData).control = SectorData.SectorControl.CONTESTED
	(sectors[0] as SectorData).adjacent_indices = [1]
	(sectors[1] as SectorData).adjacent_indices = [0, 2]
	(sectors[2] as SectorData).adjacent_indices = [1, 3]
	(sectors[3] as SectorData).adjacent_indices = [2]

	var dists: Array[int] = gen._bfs_from_friendly(sectors)
	eq("dist[0] friendly = 0", dists[0], 0)
	eq("dist[1] 1 hop = 1",    dists[1], 1)
	eq("dist[2] 2 hops = 2",   dists[2], 2)
	eq("dist[3] 3 hops = 3",   dists[3], 3)
	gen.free()


func _test_border_only_strike() -> void:
	var gen: Node = _make_gen()
	# F(0) — E_border(1, has cruiser) — E_deep(2, has cruiser)
	var f := _make_sector(SectorData.SectorControl.FRIENDLY)
	var e_border := _make_sector(SectorData.SectorControl.ENEMY, false, {"cruisers": 1})
	var e_deep   := _make_sector(SectorData.SectorControl.ENEMY, false, {"cruisers": 2})
	f.adjacent_indices       = [1]
	e_border.adjacent_indices = [0, 2]
	e_deep.adjacent_indices   = [1]
	var sectors: Array = [f, e_border, e_deep]

	var m: MissionData = gen._try_strike(sectors, -1, _friendly_ctx(gen, sectors))
	ok("strike targets border sector (idx 1), not deep (idx 2)",
		m != null and m.target_sector_idx == 1)
	gen.free()


func _test_border_only_sweep() -> void:
	var gen: Node = _make_gen()
	# F(0) — E_border(1, 2 destroyers) — E_deep(2, 3 destroyers)
	var f        := _make_sector(SectorData.SectorControl.FRIENDLY)
	var e_border := _make_sector(SectorData.SectorControl.ENEMY, false, {"destroyers": 2})
	var e_deep   := _make_sector(SectorData.SectorControl.ENEMY, false, {"destroyers": 3})
	f.adjacent_indices       = [1]
	e_border.adjacent_indices = [0, 2]
	e_deep.adjacent_indices   = [1]
	var sectors: Array = [f, e_border, e_deep]

	var m: MissionData = gen._try_sweep(sectors, -1, _friendly_ctx(gen, sectors))
	ok("sweep targets border sector (idx 1), not deep (idx 2)",
		m != null and m.target_sector_idx == 1)
	gen.free()


func _test_border_only_recon() -> void:
	var gen: Node = _make_gen()
	# F(0) — E_border(1) — E_deep(2)
	var f        := _make_sector(SectorData.SectorControl.FRIENDLY)
	var e_border := _make_sector(SectorData.SectorControl.ENEMY)
	var e_deep   := _make_sector(SectorData.SectorControl.ENEMY)
	f.adjacent_indices       = [1]
	e_border.adjacent_indices = [0, 2]
	e_deep.adjacent_indices   = [1]
	var sectors: Array = [f, e_border, e_deep]

	var m: MissionData = gen._try_recon(sectors, -1, _friendly_ctx(gen, sectors))
	ok("recon targets border sector (idx 1), not deep (idx 2)",
		m != null and m.target_sector_idx == 1)
	gen.free()


# ── M4 side-parameterization ─────────────────────────────────────────────────
# Mirror of _test_border_only_strike from the ENEMY side: the enemy commander
# should target a FRIENDLY border sector holding a cruiser, picking the border
# (1 hop from enemy space) over the deeper friendly sector. Proves own/foe
# swap is symmetric — the same builder fires for either side.
func _test_enemy_side_strike() -> void:
	var gen: Node = _make_gen()
	# E(0) — F_border(1, has cruiser) — F_deep(2, has cruiser)
	# From the ENEMY perspective: own = ENEMY, foe = FRIENDLY. The friendly
	# fleet is the "enemy" the bot strikes, so put cruisers in friendly_fleet.
	var e := SectorData.new()
	e.control = SectorData.SectorControl.ENEMY
	e.strategic_value = 2
	var f_border := SectorData.new()
	f_border.control = SectorData.SectorControl.FRIENDLY
	f_border.strategic_value = 2
	f_border.friendly_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 1, "support_carriers": 0, "carriers": 0}
	var f_deep := SectorData.new()
	f_deep.control = SectorData.SectorControl.FRIENDLY
	f_deep.strategic_value = 2
	f_deep.friendly_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 2, "support_carriers": 0, "carriers": 0}
	e.adjacent_indices        = [1]
	f_border.adjacent_indices = [0, 2]
	f_deep.adjacent_indices   = [1]
	for s in [e, f_border, f_deep]:
		s.recompute_strength()
	var sectors: Array = [e, f_border, f_deep]

	var m: MissionData = gen._try_strike(sectors, -1, _enemy_ctx(gen, sectors))
	ok("enemy-side strike targets friendly border (idx 1), not deep (idx 2)",
		m != null and m.target_sector_idx == 1)
	gen.free()


func _test_anchor_for_side() -> void:
	var gen: Node = _make_gen()
	var hq := _make_sector(SectorData.SectorControl.FRIENDLY, true)
	var mid := _make_sector(SectorData.SectorControl.CONTESTED)
	var origin := _make_sector(SectorData.SectorControl.ENEMY)
	origin.is_enemy_origin = true
	var sectors: Array = [hq, mid, origin]
	eq("anchor friendly = HQ idx 0",
		gen._anchor_for_side(sectors, SectorData.SectorControl.FRIENDLY), 0)
	eq("anchor enemy = enemy-origin idx 2",
		gen._anchor_for_side(sectors, SectorData.SectorControl.ENEMY), 2)
	gen.free()


# ── Deterministic dispatch gates ─────────────────────────────────────────────
# The ESCORT / RECON gates were keyed on (campaign_seed, salt) alone, so the
# same float came back for every generation in a campaign — one campaign-wide
# coin flip instead of a per-mission roll. The key now folds the war tick and
# the generating side, both already-synchronized state.
func _test_dispatch_gate_varies() -> void:
	var gen: Node = _make_gen()
	var sectors: Array = [
		_make_sector(SectorData.SectorControl.FRIENDLY, true),
		_make_sector(SectorData.SectorControl.ENEMY),
	]
	(sectors[0] as SectorData).adjacent_indices = [1]
	(sectors[1] as SectorData).adjacent_indices = [0]
	(sectors[1] as SectorData).is_enemy_origin = true
	var ctx = _friendly_ctx(gen, sectors)

	var saved_seed: int = WarStateManager.campaign_seed
	var saved_tick: int = WarStateManager.war_tick_count
	WarStateManager.campaign_seed = 12345

	# Within ONE campaign, walking the war forward must move the gates.
	var escort_rolls: Array[float] = []
	var recon_rolls:  Array[float] = []
	var escort_open := 0
	var recon_open  := 0
	for t in 16:
		WarStateManager.war_tick_count = t
		var er: float = gen._dispatch_roll(MissionGenScript._SALT_ESCORT_PICK, ctx)
		var rr: float = gen._dispatch_roll(MissionGenScript._SALT_RECON_PICK, ctx)
		escort_rolls.append(er)
		recon_rolls.append(rr)
		if er < MissionGenScript.ESCORT_PICK_CHANCE:
			escort_open += 1
		if rr < MissionGenScript.RECON_PICK_CHANCE:
			recon_open += 1

	var escort_distinct := {}
	var recon_distinct  := {}
	for v: float in escort_rolls:
		escort_distinct[v] = true
	for v: float in recon_rolls:
		recon_distinct[v] = true
	ok("escort gate roll varies across war ticks", escort_distinct.size() > 1)
	ok("recon gate roll varies across war ticks",  recon_distinct.size() > 1)
	ok("escort gate both opens and closes over 16 ticks",
		escort_open > 0 and escort_open < 16)
	ok("recon gate both opens and closes over 16 ticks",
		recon_open > 0 and recon_open < 16)

	# The two gates are independent streams, not the same float twice.
	WarStateManager.war_tick_count = 3
	ok("escort and recon gates are independent streams",
		gen._dispatch_roll(MissionGenScript._SALT_ESCORT_PICK, ctx)
			!= gen._dispatch_roll(MissionGenScript._SALT_RECON_PICK, ctx))

	# Lockstep: same (campaign_seed, war tick, side) must reproduce exactly.
	var repeat: float = gen._dispatch_roll(MissionGenScript._SALT_ESCORT_PICK, ctx)
	WarStateManager.war_tick_count = 9
	var elsewhere: float = gen._dispatch_roll(MissionGenScript._SALT_ESCORT_PICK, ctx)
	WarStateManager.war_tick_count = 3
	eq("escort gate reproducible for same (seed, tick, side)",
		gen._dispatch_roll(MissionGenScript._SALT_ESCORT_PICK, ctx), repeat)
	ok("escort gate differs on another war tick", elsewhere != repeat)

	# ...and the two sides roll independently of each other.
	var enemy_ctx = _enemy_ctx(gen, sectors)
	var sides_differ := false
	for t in 16:
		WarStateManager.war_tick_count = t
		if gen._dispatch_roll(MissionGenScript._SALT_ESCORT_PICK, ctx) \
				!= gen._dispatch_roll(MissionGenScript._SALT_ESCORT_PICK, enemy_ctx):
			sides_differ = true
			break
	ok("escort gate rolls per side, not once for both", sides_differ)

	# A different campaign on the same tick must not replay the same sequence.
	WarStateManager.campaign_seed = 999
	var other_campaign_differs := false
	for t in 16:
		WarStateManager.war_tick_count = t
		if gen._dispatch_roll(MissionGenScript._SALT_ESCORT_PICK, ctx) != escort_rolls[t]:
			other_campaign_differs = true
			break
	ok("escort gate differs across campaign seeds", other_campaign_differs)

	WarStateManager.campaign_seed = saved_seed
	WarStateManager.war_tick_count = saved_tick
	gen.free()


# ── Fallback RECON snapshots the FOE's fleet, not its own ────────────────────
# `_build_recon_for` hard-coded `s.enemy_fleet`, so an enemy-side commander's
# padded RECON reported its OWN fleet as the opposition. Every other builder
# goes through `_foe_fleet(s, ctx)`; this one now does too.
func _test_build_recon_uses_foe_fleet() -> void:
	var gen: Node = _make_gen()
	var s := SectorData.new()
	s.control          = SectorData.SectorControl.CONTESTED
	s.strategic_value  = 2
	s.friendly_fleet   = {"frigates": 4, "destroyers": 3, "cruisers": 2,
		"support_carriers": 0, "carriers": 0}
	s.enemy_fleet      = {"frigates": 9, "destroyers": 8, "cruisers": 7,
		"support_carriers": 0, "carriers": 0}
	s.recompute_strength()

	var hq := _make_sector(SectorData.SectorControl.FRIENDLY, true)
	var origin := _make_sector(SectorData.SectorControl.ENEMY)
	origin.is_enemy_origin = true
	var sectors: Array = [hq, s, origin]

	var mf: MissionData = gen._build_recon_for(s, 1, _friendly_ctx(gen, sectors))
	eq("friendly-side recon snapshots the enemy fleet (frigates)",
		int(mf.enemy_fleet_snapshot.get("frigates", 0)), 9)
	eq("friendly-side recon snapshots the enemy fleet (cruisers)",
		int(mf.enemy_fleet_snapshot.get("cruisers", 0)), 7)

	var me: MissionData = gen._build_recon_for(s, 1, _enemy_ctx(gen, sectors))
	eq("enemy-side recon snapshots the friendly fleet (frigates)",
		int(me.enemy_fleet_snapshot.get("frigates", 0)), 4)
	eq("enemy-side recon snapshots the friendly fleet (cruisers)",
		int(me.enemy_fleet_snapshot.get("cruisers", 0)), 2)

	# The snapshot is a copy — mutating it must not write back into the sector.
	me.enemy_fleet_snapshot["frigates"] = 99
	eq("recon snapshot is a duplicate, not the live fleet dict",
		int(s.friendly_fleet.get("frigates", 0)), 4)
	gen.free()


# ── STRIKE posture is per (campaign, sector), not per sector alone ───────────
# The posture roll was seeded from `hash(best_idx)`, so sector N drew the same
# posture in every campaign ever played. campaign_seed is now folded in; the
# per-target stability the briefing relies on is unchanged.
func _test_strike_posture_per_campaign() -> void:
	var gen: Node = _make_gen()
	var f := _make_sector(SectorData.SectorControl.FRIENDLY, true)
	var e := _make_sector(SectorData.SectorControl.ENEMY, false, {"cruisers": 1})
	f.adjacent_indices = [1]
	e.adjacent_indices = [0]
	var sectors: Array = [f, e]
	var ctx = _friendly_ctx(gen, sectors)

	var saved_seed: int = WarStateManager.campaign_seed

	# Stable within a campaign: re-rolling the mission set offers the same intel.
	WarStateManager.campaign_seed = 12345
	var a: MissionData = gen._try_strike(sectors, -1, ctx)
	var b: MissionData = gen._try_strike(sectors, -1, ctx)
	ok("strike posture is stable for the same (campaign_seed, sector)",
		a != null and b != null and a.archetype == b.archetype)
	ok("strike posture is a valid archetype", a != null and a.archetype >= 0 and a.archetype <= 2)

	# ...but not frozen across campaigns.
	var seen := {}
	for seed_v in range(1, 11):
		WarStateManager.campaign_seed = seed_v
		var m: MissionData = gen._try_strike(sectors, -1, ctx)
		if m != null:
			seen[m.archetype] = true
	ok("strike posture differs across campaign seeds", seen.size() > 1)

	WarStateManager.campaign_seed = saved_seed
	gen.free()


# SectorGraph is the one BFS over SectorData.adjacent_indices. dist_array is the
# flat form MissionGenerator's builders index by sector; the sentinel is a
# required argument so no call site can inherit the wrong one silently.
func _test_sector_graph_dist_array() -> void:
	# F(0) — C(1) — E(2) — E(3),  plus an ISOLATED E(4) with no edges.
	var sectors: Array = []
	for _i in 5:
		sectors.append(_make_sector(SectorData.SectorControl.ENEMY))
	(sectors[0] as SectorData).control = SectorData.SectorControl.FRIENDLY
	(sectors[1] as SectorData).control = SectorData.SectorControl.CONTESTED
	(sectors[0] as SectorData).adjacent_indices = [1]
	(sectors[1] as SectorData).adjacent_indices = [0, 2]
	(sectors[2] as SectorData).adjacent_indices = [1, 3]
	(sectors[3] as SectorData).adjacent_indices = [2]
	(sectors[4] as SectorData).adjacent_indices = []

	var d := SGraph.dist_array(sectors, [0], SGraph.UNREACHABLE)
	eq("dist_array source = 0", d[0], 0)
	eq("dist_array 1 hop", d[1], 1)
	eq("dist_array 3 hops", d[3], 3)
	eq("dist_array isolated = UNREACHABLE", d[4], SGraph.UNREACHABLE)
	ok("UNREACHABLE sorts after every real hop count", SGraph.UNREACHABLE > d[3])

	# The caller owns the sentinel: the same graph with a -1 convention.
	var dn := SGraph.dist_array(sectors, [0], -1)
	eq("caller-chosen sentinel is honoured", dn[4], -1)

	# Reachable-only Dictionary form — "unreachable" is absence, so it cannot
	# take part in a comparison at all.
	var dict := SGraph.distances(sectors, [0])
	ok("distances omits the unreachable sector", not dict.has(4))
	eq("distances covers the reachable component", dict.size(), 4)

	# Multi-source: every FRIENDLY sector is a source at distance 0.
	var from_side := SGraph.dist_array(
		sectors, SGraph.sectors_controlled_by(sectors, SectorData.SectorControl.FRIENDLY),
		SGraph.UNREACHABLE)
	eq("side BFS matches the generator helper", str(from_side.slice(0, 4)), str([0, 1, 2, 3]))

	# max_hops bounds the walk (GameManager's start-sector radius query).
	var near := SGraph.distances(sectors, [0], 2)
	ok("max_hops stops at the radius", near.has(2) and not near.has(3))


# The generator's builders rely on UNREACHABLE sorting LAST. A -1 sentinel would
# invert every one of them, so pin the direction here rather than in prose.
func _test_unreachable_sorts_last() -> void:
	var gen: Node = _make_gen()
	# F(0) — E(1),  and an unreachable E(2) with no edges at all.
	var f := _make_sector(SectorData.SectorControl.FRIENDLY)
	var near := _make_sector(SectorData.SectorControl.ENEMY, false, {"frigates": 1})
	var island := _make_sector(SectorData.SectorControl.ENEMY, false, {"frigates": 1})
	f.adjacent_indices = [1]
	near.adjacent_indices = [0]
	island.adjacent_indices = []
	var sectors: Array = [f, near, island]

	var dists: Array[int] = gen._bfs_from_friendly(sectors)
	eq("reachable enemy is 1 hop", dists[1], 1)
	ok("island is unreachable, not nearest", dists[2] > dists[1])

	# The ascending sort the RECON top-up uses must put the island LAST.
	var ordered: Array[int] = [2, 1]
	ordered.sort_custom(func(a, b): return dists[a] < dists[b])
	eq("ascending sort puts the unreachable sector last", str(ordered), str([1, 2]))
	gen.free()
