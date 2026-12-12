class_name SectorGraph
extends RefCounted

# ── One breadth-first search over SectorData.adjacent_indices ────────────────
#
# Seven hand-rolled BFS copies existed over the strategic adjacency graph
# (SectorMapGenerator x2, MissionGenerator, BotCommander, StrategicOverlay,
# WarMapDisplay, TacticalView), plus a bounded frontier walk in GameManager.
# They agreed on the traversal and disagreed on everything around it — most
# dangerously on what "unreachable" means.
#
# PURE AND STATIC, like scripts/sim/TacticalBotController.gd: no autoload
# access, no WarStateManager, no node state. `sectors` is always passed in
# (callers hold WarStateManager.sectors, a test holds a hand-built array), so
# the module is trivially testable and safe to call from the lockstep sim.
#
# DETERMINISM. Neighbours are visited in adjacency-list order and the queue is
# FIFO, so the visit order — and therefore the Dictionary insertion order of
# every result — is a pure function of the (synchronized) sector map. Callers
# on sim paths may rely on that order; callers must NOT rely on any ordering
# the graph itself does not fix.
#
# ── The unreachable sentinel ────────────────────────────────────────────────
#
# The copies used two sentinels that sort in OPPOSITE directions: `-1` (sorts
# FIRST, wins every `<` comparison) and `9999` (sorts LAST, loses every one).
# Swapping one for the other silently inverts target selection — in
# BotCommander that is synchronized sim state.
#
# So the canonical results here carry NO sentinel at all:
#
#   distances() / prev_map()  — Dictionaries holding ONLY reachable sectors.
#                               "Unreachable" is absence, which cannot take
#                               part in a `<` or a sort_custom.
#
# The int-returning adapters below exist for call sites that genuinely need a
# flat value (an Array[int] indexed by sector, a hop count in a score term).
# They take `unreachable` as a REQUIRED argument — no default — so every call
# site states its own convention in one visible place, and a reviewer can check
# it against the comparison right next to it. UNREACHABLE (9999) is the value
# for "must sort last / must never win a minimum"; pass -1 only where the
# caller tests `>= 0` before using the result.
const UNREACHABLE := 9999


# Hop distance from the nearest member of `sources` to every REACHABLE sector,
# as {sector_index: hops}. Sources are distance 0. Unreachable sectors are
# absent from the result — never present with a magic value.
#
# `max_hops >= 0` stops the expansion at that radius (a bounded neighbourhood
# query); -1 (the default) walks the whole component.
static func distances(sectors: Array, sources: Array, max_hops: int = -1) -> Dictionary:
	var dist: Dictionary = {}
	var queue: Array[int] = []
	var n := sectors.size()
	for s in sources:
		var si := int(s)
		if si < 0 or si >= n or dist.has(si):
			continue
		dist[si] = 0
		queue.append(si)
	# Head index instead of pop_front: same FIFO order, no O(n) shift per pop.
	var head := 0
	while head < queue.size():
		var cur: int = queue[head]
		head += 1
		var d: int = int(dist[cur]) + 1
		if max_hops >= 0 and d > max_hops:
			continue
		for nb in sectors[cur].adjacent_indices:
			var ni := int(nb)
			if dist.has(ni):
				continue
			dist[ni] = d
			queue.append(ni)
	return dist


# Per-sector hop distances as an Array[int] of size sectors.size(), for callers
# that index by sector in a hot loop. `unreachable` is REQUIRED — see the
# sentinel note in the header.
static func dist_array(sectors: Array, sources: Array, unreachable: int) -> Array[int]:
	var n := sectors.size()
	var out: Array[int] = []
	out.resize(n)
	out.fill(unreachable)
	var dist := distances(sectors, sources)
	for k: int in dist:
		if k >= 0 and k < n:
			out[k] = int(dist[k])
	return out


# Every sector index whose control matches `side`. The usual `sources` argument
# for a "distance from our territory" query.
static func sectors_controlled_by(sectors: Array, side: int) -> Array[int]:
	var out: Array[int] = []
	for i in sectors.size():
		if int(sectors[i].control) == side:
			out.append(i)
	return out


# BFS predecessor map rooted at `src`: prev[i] is the sector i was first
# reached from, with prev[src] == src. Only reachable sectors are present.
# Empty when `src` is out of range.
static func prev_map(sectors: Array, src: int) -> Dictionary:
	if src < 0 or src >= sectors.size():
		return {}
	var prev: Dictionary = {src: src}
	var queue: Array[int] = [src]
	var head := 0
	while head < queue.size():
		var cur: int = queue[head]
		head += 1
		for nb in sectors[cur].adjacent_indices:
			var ni := int(nb)
			if not prev.has(ni):
				prev[ni] = cur
				queue.append(ni)
	return prev


# Hop count along a prev_map rooted at `from_idx`. 0 when from == to;
# `unreachable` when no chain leads back to the root.
static func hops_via_prev(prev: Dictionary, from_idx: int, to_idx: int,
		unreachable: int) -> int:
	if from_idx == to_idx:
		return 0
	var n := 0
	var cur := to_idx
	while cur != from_idx:
		if not prev.has(cur):
			return unreachable
		var p: int = int(prev[cur])
		# p == cur is the root marker of a DIFFERENT root — the chain cannot
		# reach from_idx. Guards against spinning forever on a mismatched map.
		if p == cur:
			return unreachable
		cur = p
		n += 1
		if n > prev.size():
			return unreachable
	return n


# Shortest path along a prev_map rooted at `from_idx`, as sector indices
# EXCLUDING `from_idx` and ending at `to_idx`. Empty when from == to or when
# `to_idx` is unreachable.
static func path_via_prev(prev: Dictionary, from_idx: int, to_idx: int) -> Array:
	var rev: Array = []
	if from_idx == to_idx:
		return rev
	var cur := to_idx
	while cur != from_idx:
		if not prev.has(cur):
			return []
		var p: int = int(prev[cur])
		if p == cur:
			return []
		rev.append(cur)
		cur = p
		if rev.size() > prev.size():
			return []
	rev.reverse()
	return rev


# Hop count between two sectors. `unreachable` is REQUIRED (header note).
# Out-of-range indices are unreachable — including from == to, which is why
# this is checked BEFORE the equality case.
static func hops(sectors: Array, from_idx: int, to_idx: int, unreachable: int) -> int:
	var n := sectors.size()
	if from_idx < 0 or from_idx >= n or to_idx < 0 or to_idx >= n:
		return unreachable
	if from_idx == to_idx:
		return 0
	return hops_via_prev(prev_map(sectors, from_idx), from_idx, to_idx, unreachable)


# Shortest path from `from_idx` to `to_idx`, excluding `from_idx` and ending at
# `to_idx`. Empty when already there, out of range, or unreachable.
static func path(sectors: Array, from_idx: int, to_idx: int) -> Array:
	var n := sectors.size()
	if from_idx < 0 or from_idx >= n or to_idx < 0 or to_idx >= n:
		return []
	return path_via_prev(prev_map(sectors, from_idx), from_idx, to_idx)


# First sector to jump to when travelling from `from_idx` toward `to_idx` —
# `to_idx` itself when it is directly adjacent, and `to_idx` when you are
# already there. `none` is returned for out-of-range or unreachable targets;
# it is REQUIRED for the same reason the other sentinels are.
static func next_hop(sectors: Array, from_idx: int, to_idx: int, none: int) -> int:
	var n := sectors.size()
	if from_idx < 0 or from_idx >= n or to_idx < 0 or to_idx >= n:
		return none
	if from_idx == to_idx:
		return to_idx
	var prev := prev_map(sectors, from_idx)
	if not prev.has(to_idx):
		return none
	var node := to_idx
	var guard := 0
	while int(prev[node]) != from_idx:
		node = int(prev[node])
		guard += 1
		if guard > prev.size():
			return none
	return node
